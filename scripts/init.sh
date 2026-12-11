#!/usr/bin/env bash
# Phase 1 - immutable Kafka identity, Kafbat credentials, Routes, TLS CA and PVC.
# Does NOT create any application StatefulSet/Deployment/Service/ConfigMap.
set -Eeuo pipefail
umask 077
for cmd in oc openssl base64 cmp sed grep tr; do command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 1; }; done
NS="$(oc project -q)"
[[ "$NS" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { echo "Select a valid OpenShift namespace" >&2; exit 1; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERT_DAYS="${CERT_DAYS:-365}"
[[ "$CERT_DAYS" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid CERT_DAYS" >&2; exit 1; }
HOST=EXTERNAL_HOST_PLACEHOLDER
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
info(){ printf '\n==> %s\n' "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
exists(){ local result; result="$(oc get "$1" -n "$NS" --ignore-not-found -o name)" || { echo "Cannot read $1" >&2; exit 1; }; [[ -n "$result" ]]; }
route_apply(){
  local path="$1" resource="$2" file="$TMP/route.yaml"
  if exists "$resource"; then info "REUSE $resource"; return; fi
  sed "s/namespace: midlleware/namespace: $NS/g" "$ROOT/$path" > "$file"
  oc apply -n "$NS" -f "$file" >/dev/null
  info "CREATED $resource"
}
# The two Routes are stable prerequisites, with their original hostnames.
ensure(){
  local resource="$1" id="$2"
  case "$id" in
    uiroute) route_apply "kafka-ui/route.yaml" "$resource" ;;
    extroute) route_apply "kafka-broker/route-external.yaml" "$resource" ;;
    *) die "Init can only create Routes, got: $id" ;;
  esac
}
info "Initialize permanent Kafka prerequisites in namespace $NS"
# Validate the intended broker configuration before creating anything.
for invariant in 'KAFKA_NODE_ID: "1"' 'KAFKA_PROCESS_ROLES: "broker,controller"' 'KAFKA_LOG_DIRS: "/var/lib/kafka/data/kafka-logs"' 'KAFKA_LISTENER_NAME_EXTERNAL_SSL_CLIENT_AUTH: "required"'; do
  grep -Fxq "  $invariant" "$ROOT/kafka-broker/configmap.yaml" || die "Unsafe broker config: $invariant"
done
oc get storageclass gp3 >/dev/null || die "StorageClass gp3 missing"

# Preflight BEFORE modifying any resource. Existing storage or workload means
# a TLS identity may already have been in use; never auto-rotate it.
if exists sts/kafka-poc || exists pvc/kafka-data-kafka-poc-0; then
  for prereq in secret/kafka-poc-cluster-id secret/kafka-poc-external-tls secret/kafka-poc-client-tls; do
    exists "$prereq" || die "Existing Kafka StatefulSet/PVC but prerequisite $prereq is missing. Restore the original Secret from backup; do NOT create a new CA or Cluster ID."
  done
fi
# KRaft ID remains tied to the same PVC.
if exists pvc/kafka-data-kafka-poc-0 && ! exists secret/kafka-poc-cluster-id; then
  die "Kafka PVC exists but Cluster ID Secret is missing. Restore the original ID."
fi
if ! exists secret/kafka-poc-cluster-id; then
  ID="$(openssl rand -base64 16 | tr '+/' '-_' | tr -d '=\n')"
  oc create secret generic kafka-poc-cluster-id -n "$NS" --from-literal="CLUSTER_ID=$ID" >/dev/null
  unset ID
fi

# Existing Kafbat credentials are durable. Never rotate them on reinstall.
# --ignore-not-found distinguishes absence from forbidden/API failures.
UI_SECRET_NAME="$(oc get secret kafbat-ui-auth -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
if [[ "$UI_SECRET_NAME" == kafbat-ui-auth ]]; then
  info "REUSE existing Kafbat Secret: kafbat-ui-auth (credentials unchanged)"
else
  PASS="$(openssl rand -hex 20)"
  if oc create secret generic kafbat-ui-auth -n "$NS" \
      --from-literal=username=admin --from-literal="password=$PASS" >/dev/null; then
    info "CREATED Kafbat login Secret"
  else
    # Race-safe: another process might have created it while installing.
    [[ "$(oc get secret kafbat-ui-auth -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')" == kafbat-ui-auth ]] \
      || die "Unable to create or read Kafbat Secret"
    info "REUSE Kafbat Secret created concurrently"
  fi
  unset PASS
fi
# Check the expected keys, without printing their credentials.
for KEY in username password; do
  KEY_PRESENT="$(oc get secret kafbat-ui-auth -n "$NS" -o "go-template={{if index .data \"$KEY\"}}yes{{end}}")"
  [[ "$KEY_PRESENT" == yes ]] || die "Existing Secret kafbat-ui-auth lacks key '$KEY'; restore its original values before installation."
done
ensure route/kafka-ui uiroute
[[ "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.tls.termination}')" == edge ]] || die "Kafbat Route must use edge TLS"
# Kafka native TLS on 443, using OpenShift passthrough/SNI (not REST Proxy).
ROUTE_PREEXISTED=0
exists route/kafka-poc-external && ROUTE_PREEXISTED=1
ensure route/kafka-poc-external extroute
[[ "$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.tls.termination}')" == passthrough ]] || die "Kafka Route must be passthrough"
HOST="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.host}')"
[[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Kafka Route hostname"

# Existing Routes are kept deliberately across clean/install cycles.
# TLS can only be newly issued without a Kafka StatefulSet or PVC.
# In an existing installation missing TLS must be recovered explicitly, not rotated.
# Their presence alone does not mean a prior TLS identity was issued.
SERVER_TLS_SECRET="$(oc get secret kafka-poc-external-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
if [[ -z "$SERVER_TLS_SECRET" ]]; then
  # An interrupted install can have CA + client Secrets but no broker Secret.
  # Recover the missing server certificate using the SAME CA, keeping clients valid.
  CLIENT_TLS_SECRET="$(oc get secret kafka-poc-client-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  SIGNING_CA_SECRET="$(oc get secret kafka-poc-ca-signing -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  # Cannot infer the listener from Pod env: it now comes from ConfigMap/envFrom.
  # Reissue of original client/server identity is blocked by preflight whenever
  # a PVC or StatefulSet exists. A pre-PVC incomplete init may reuse its signing CA.
  REUSE_CA=0
  if [[ -n "$SIGNING_CA_SECRET" ]]; then
    info "RECOVER: use original signing CA from secret/kafka-poc-ca-signing"
    oc get secret kafka-poc-ca-signing -n "$NS" -o 'jsonpath={.data.ca\.crt}' | base64 -d > "$TMP/ca.crt"
    oc get secret kafka-poc-ca-signing -n "$NS" -o 'jsonpath={.data.ca\.key}' | base64 -d > "$TMP/ca.key"
    [[ -s "$TMP/ca.crt" && -s "$TMP/ca.key" ]] || die "Signing CA Secret incomplete. Restore its original data."
    # Verify the key genuinely belongs to this CA without displaying either.
    openssl x509 -in "$TMP/ca.crt" -noout -checkend 0 >/dev/null || die "Signing CA certificate expired."
    openssl x509 -in "$TMP/ca.crt" -pubkey -noout | openssl pkey -pubin -outform DER > "$TMP/ca-cert-pub.der"
    openssl pkey -in "$TMP/ca.key" -pubout -outform DER > "$TMP/ca-key-pub.der"
    cmp -s "$TMP/ca-cert-pub.der" "$TMP/ca-key-pub.der" || die "Signing CA certificate and private key do not match."
    if [[ -n "$CLIENT_TLS_SECRET" ]]; then
      oc get secret kafka-poc-client-tls -n "$NS" -o 'jsonpath={.data.ca\.crt}' | base64 -d > "$TMP/client-ca.crt"
      [[ -s "$TMP/client-ca.crt" ]] || die "Existing client Secret lacks its CA; cannot safely recover TLS."
      openssl x509 -in "$TMP/client-ca.crt" -outform DER > "$TMP/client-ca.der"
      openssl x509 -in "$TMP/ca.crt" -outform DER > "$TMP/ca.der"
      cmp -s "$TMP/client-ca.der" "$TMP/ca.der" || die "Client and signing CA differ; refusing to invalidate existing client certs."
      info "REUSE existing client identity and credentials"
    fi
    REUSE_CA=1
  elif [[ -n "$CLIENT_TLS_SECRET" ]]; then
    info "TLS RECOVERY BLOCKED: existing client identity or EXTERNAL listener, but signing CA unavailable"
    info "Inspect existing Secrets: oc get secrets -n $NS | grep kafka-poc"
    die "Restore original kafka-poc-external-tls or kafka-poc-ca-signing from backup; new server cert cannot be signed by the original CA."
  else
    info "Generate a new TLS CA (first install only)"
    openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days "$CERT_DAYS" \
      -subj '/CN=Kafka POC local CA' -addext 'basicConstraints=critical,CA:TRUE' \
      -addext 'keyUsage=critical,keyCertSign,cRLSign' \
      -keyout "$TMP/ca.key" -out "$TMP/ca.crt" >/dev/null 2>&1
  fi
  if [[ "$ROUTE_PREEXISTED" == 1 ]]; then
    info "REUSE existing Kafka passthrough Route $HOST"
  fi
  info "Issue server TLS certificate for existing Route using preserved CA"
  openssl req -new -newkey rsa:3072 -sha256 -nodes -subj '/CN=kafka-poc-server' \
    -keyout "$TMP/server.key" -out "$TMP/server.csr" >/dev/null 2>&1
  printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' "$HOST" > "$TMP/server.ext"
  openssl x509 -req -sha256 -days "$CERT_DAYS" -in "$TMP/server.csr" \
    -CA "$TMP/ca.crt" -CAkey "$TMP/ca.key" -CAcreateserial \
    -extfile "$TMP/server.ext" -out "$TMP/server.crt" >/dev/null 2>&1
  # Only create a client when it does not already exist. Existing client certs
  # must never be replaced by a broker-recovery operation.
  if [[ -z "$CLIENT_TLS_SECRET" ]]; then
    openssl req -new -newkey rsa:3072 -sha256 -nodes -subj '/CN=kafka-poc-client' \
      -keyout "$TMP/client.key" -out "$TMP/client.csr" >/dev/null 2>&1
    printf 'extendedKeyUsage=clientAuth\nbasicConstraints=CA:FALSE\n' > "$TMP/client.ext"
    openssl x509 -req -sha256 -days "$CERT_DAYS" -in "$TMP/client.csr" \
      -CA "$TMP/ca.crt" -CAkey "$TMP/ca.key" -CAserial "$TMP/ca.srl" \
      -extfile "$TMP/client.ext" -out "$TMP/client.crt" >/dev/null 2>&1
    openssl verify -CAfile "$TMP/ca.crt" -purpose sslclient "$TMP/client.crt" >/dev/null
  fi
  openssl verify -CAfile "$TMP/ca.crt" -purpose sslserver -verify_hostname "$HOST" "$TMP/server.crt" >/dev/null
  SPASS="$(openssl rand -hex 20)"
  export SPASS
  openssl pkcs12 -export -name kafka-poc-server -inkey "$TMP/server.key" \
    -in "$TMP/server.crt" -certfile "$TMP/ca.crt" -out "$TMP/server.p12" \
    -passout env:SPASS >/dev/null 2>&1
  if [[ -z "$CLIENT_TLS_SECRET" ]]; then
    CPASS="$(openssl rand -hex 20)"
    export CPASS
    openssl pkcs12 -export -name kafka-poc-client -inkey "$TMP/client.key" \
      -in "$TMP/client.crt" -certfile "$TMP/ca.crt" -out "$TMP/client.p12" \
      -passout env:CPASS >/dev/null 2>&1
  fi
  oc create secret generic kafka-poc-external-tls -n "$NS" \
    --from-file=server.p12="$TMP/server.p12" --from-file=ca.crt="$TMP/ca.crt" \
    --from-literal="keystore-password=$SPASS" >/dev/null
  if [[ -z "$CLIENT_TLS_SECRET" ]]; then
    printf 'security.protocol=SSL\nssl.truststore.type=PEM\nssl.truststore.location=/etc/kafka/client/ca.crt\nssl.keystore.type=PKCS12\nssl.keystore.location=/etc/kafka/client/client.p12\nssl.keystore.password=%s\n' "$CPASS" > "$TMP/client.properties"
    if command -v keytool >/dev/null 2>&1; then
      keytool -importkeystore -noprompt -srckeystore "$TMP/client.p12" \
        -srcstoretype PKCS12 -srcstorepass:env CPASS -destkeystore "$TMP/client-keystore.jks" \
        -deststoretype JKS -deststorepass:env CPASS -destkeypass:env CPASS >/dev/null 2>&1
      keytool -importcert -noprompt -alias kafka-ca -file "$TMP/ca.crt" \
        -keystore "$TMP/truststore.jks" -storetype JKS -storepass:env CPASS >/dev/null 2>&1
      printf 'security.protocol=SSL\nssl.truststore.type=JKS\nssl.truststore.location=/etc/kafka/client/truststore.jks\nssl.truststore.password=%s\nssl.keystore.type=JKS\nssl.keystore.location=/etc/kafka/client/client-keystore.jks\nssl.keystore.password=%s\nssl.key.password=%s\n' \
        "$CPASS" "$CPASS" "$CPASS" > "$TMP/client-jks.properties"
      oc create secret generic kafka-poc-client-tls -n "$NS" \
        --from-file=client.p12="$TMP/client.p12" --from-file=ca.crt="$TMP/ca.crt" \
        --from-file=client.properties="$TMP/client.properties" \
        --from-file=client-keystore.jks="$TMP/client-keystore.jks" \
        --from-file=truststore.jks="$TMP/truststore.jks" \
        --from-file=client-jks.properties="$TMP/client-jks.properties" >/dev/null
    else
      oc create secret generic kafka-poc-client-tls -n "$NS" \
        --from-file=client.p12="$TMP/client.p12" --from-file=ca.crt="$TMP/ca.crt" \
        --from-file=client.properties="$TMP/client.properties" >/dev/null
    fi
  fi
  # The CA signing key is very sensitive: lock down RBAC for this Secret.
  if [[ "$REUSE_CA" == 0 ]]; then
    oc create secret generic kafka-poc-ca-signing -n "$NS" \
      --from-file=ca.key="$TMP/ca.key" --from-file=ca.crt="$TMP/ca.crt" >/dev/null
  fi
  unset SPASS
  unset CPASS 2>/dev/null || true
else
  info "REUSE Kafka server TLS Secret; NO new certificates"
fi

# Check existing certificate matches Route hostname and has not expired.
oc get secret kafka-poc-external-tls -n "$NS" -o 'jsonpath={.data.server\.p12}' | base64 -d > "$TMP/active-server.p12"
STORE_PASS="$(oc get secret kafka-poc-external-tls -n "$NS" -o 'jsonpath={.data.keystore-password}' | base64 -d)"
[[ -s "$TMP/active-server.p12" && -n "$STORE_PASS" ]] || die "Invalid Kafka TLS Secret"
export STORE_PASS
openssl pkcs12 -in "$TMP/active-server.p12" -passin env:STORE_PASS -clcerts -nokeys > "$TMP/active-server.crt"
unset STORE_PASS
openssl x509 -in "$TMP/active-server.crt" -noout -checkhost "$HOST" | grep -q 'does match' || die "TLS SAN does not match Route hostname"
openssl x509 -in "$TMP/active-server.crt" -noout -checkend 0 >/dev/null || die "TLS certificate expired; explicit rotation required"
if ! exists secret/kafka-poc-client-tls; then
  info "WARNING: client Secret missing. Restore original client keys (not derivable from server Secret)."
fi
# Explicitly create/retain the PVC before application workloads.
if ! exists pvc/kafka-data-kafka-poc-0; then
  cat > "$TMP/pvc.yaml" <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: kafka-data-kafka-poc-0
  namespace: $NS
spec:
  accessModes:
  - ReadWriteOnce
  storageClassName: gp3
  resources:
    requests:
      storage: 10Gi
EOF
  oc apply -n "$NS" -f "$TMP/pvc.yaml" >/dev/null
  info "CREATED 10Gi Kafka data PVC"
else
  info "REUSE Kafka PVC; will not format, shrink or replace it"
fi
PVC_CLASS="$(oc get pvc kafka-data-kafka-poc-0 -n "$NS" -o jsonpath='{.spec.storageClassName}')"
[[ "$PVC_CLASS" == gp3 ]] || die "Existing Kafka PVC must use gp3; got: $PVC_CLASS"

for resource in secret/kafka-poc-cluster-id secret/kafbat-ui-auth secret/kafka-poc-external-tls secret/kafka-poc-client-tls route/kafka-ui route/kafka-poc-external pvc/kafka-data-kafka-poc-0; do
  exists "$resource" || die "Missing prerequisite: $resource"
done
if ! exists secret/kafka-poc-ca-signing; then
  info "WARNING: original CA signing key not stored in kafka-poc-ca-signing."
  info "Existing server and client TLS Secrets are preserved; future certificate renewal requires CA recovery or explicit rotation."
fi
info "INIT_OK: persistent PVC, identities, TLS and Routes are ready"
echo "Kafka prerequisites ready for deployment"
