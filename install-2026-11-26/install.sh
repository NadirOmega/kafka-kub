#!/usr/bin/env bash
# Kafka / OpenShift — UNE commande d'installation, manifests YAML versionnes comme source unique.
# Pas de dependance aux anciens scripts bootstrap. Conserve PVC, Routes et Secrets TLS.
set -Eeuo pipefail
umask 077
for cmd in oc openssl python3 sed base64; do
  command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 1; }
done
NS="$(oc project -q)"
[[ "$NS" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { echo "Invalid current namespace" >&2; exit 1; }
RECONCILE="$(printenv RECONCILE || echo 0)"
CERT_DAYS="$(printenv CERT_DAYS || echo 365)"
[[ "$CERT_DAYS" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid CERT_DAYS" >&2; exit 1; }
REG=image-registry.openshift-image-registry.svc:5000
SOURCE_NS=midlleware
HOST=EXTERNAL_HOST_PLACEHOLDER
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
info(){ printf '\n==> %s\n' "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
exists(){ oc get "$1" -n "$NS" -o name >/dev/null 2>&1; }
# Every resource is rendered from a tracked repository YAML: no embedded manifests.
# The same Kafka multi-document Service YAML creates headless + bootstrap Services.
render(){
  local id="$1"
  local source_file file
  case "$id" in
    head|boot) source_file="$ROOT/poc/01-services.yaml" ;;
    kbase) source_file="$ROOT/poc/03-statefulset.yaml" ;;
    srsvc) source_file="$ROOT/schema-registry/01-service.yaml" ;;
    sr) source_file="$ROOT/schema-registry/02-deployment.yaml" ;;
    kcsvc) source_file="$ROOT/kafka-connect/01-service.yaml" ;;
    kc) source_file="$ROOT/kafka-connect/02-deployment.yaml" ;;
    rpsvc) source_file="$ROOT/kafka-rest/01-service.yaml" ;;
    rp) source_file="$ROOT/kafka-rest/02-deployment.yaml" ;;
    uisvc) source_file="$ROOT/kafka-ui/01-service.yaml" ;;
    ui) source_file="$ROOT/kafka-ui/02-deployment.yaml" ;;
    uiroute) source_file="$ROOT/kafka-ui/public/01-route.yaml" ;;
    extsvc) source_file="$ROOT/kafka-external/01-service.yaml" ;;
    extroute) source_file="$ROOT/kafka-external/02-route.yaml" ;;
    ktls) source_file="$ROOT/kafka-external/statefulset.template.yaml" ;;
    *) die "Unknown manifest id: $id" ;;
  esac
  [[ -s "$source_file" ]] || die "Missing repository manifest: $source_file"
  file="$TMP/$id.yaml"
  sed -e "s/namespace: midlleware/namespace: $NS/g" \
      -e "s/\\.midlleware\\.svc/.$NS.svc/g" \
      -e "s/EXTERNAL_HOST_PLACEHOLDER/$HOST/g" "$source_file" > "$file"
  printf '%s\\n' "$file"
}
ensure(){
  local resource="$1" id="$2" file
  # Preserve assigned OpenShift Route hostnames; never recreate them implicitly.
  if [[ "$resource" == route/* ]] && exists "$resource"; then
    info "REUSE $resource (Route hostname preserved)"
    return
  fi
  file="$(render "$id")"
  oc apply -n "$NS" -f "$file" >/dev/null
  info "APPLY $resource from manifest $id"
}
image_for(){
  local image="$1" tag="$2" workload="$3" sha ns
  if exists "$workload"; then
    oc get "$workload" -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].image}'
    return
  fi
  for ns in "$NS" "$SOURCE_NS"; do
    sha="$(oc get "istag/$image:$tag" -n "$ns" -o jsonpath='{.image.metadata.name}' 2>/dev/null || true)"
    if [[ "$sha" =~ ^sha256:[a-f0-9]{64}$ ]]; then
      printf '%s/%s/%s@%s' "$REG" "$ns" "$image" "$sha"
      return
    fi
  done
  die "Missing ImageStreamTag $image:$tag. Import the image before installation."
}
apply_podspec(){
  local resource="$1" id="$2" image="$3" file
  # Always reconcile application Deployments from their actual YAML files.
  # Kafka StatefulSet remains explicitly protected against downgrading TLS.
  file="$(render "$id")"
  python3 - "$file" "$image" <<'PY'
import re,pathlib,sys
p=pathlib.Path(sys.argv[1])
s=p.read_text()
s,n=re.subn(r'(?m)^([ \t]*image: )\S+([ \t]*)$',lambda m:m.group(1)+sys.argv[2]+m.group(2),s)
if n!=1: raise SystemExit("ERROR: unexpected image line")
p.write_text(s)
PY
  oc apply -n "$NS" -f "$file" >/dev/null
  info "APPLY $resource"
}

info "Installation namespace=$NS"
oc get storageclass gp3 >/dev/null || die "StorageClass gp3 missing"

# KRaft ID remains tied to the same PVC.
if exists pvc/kafka-data-kafka-poc-0 && ! exists secret/kafka-poc-cluster-id; then
  die "Kafka PVC exists but Cluster ID Secret is missing. Restore the original ID."
fi
if ! exists secret/kafka-poc-cluster-id; then
  ID="$(python3 -c 'import uuid,base64;print(base64.urlsafe_b64encode(uuid.uuid4().bytes).decode().rstrip("="))')"
  oc create secret generic kafka-poc-cluster-id -n "$NS" --from-literal="CLUSTER_ID=$ID" >/dev/null
  unset ID
fi
# poc/01-services.yaml contains both resources; apply only once.
ensure svc/kafka-poc-headless head
exists svc/kafka-poc-bootstrap || die "Missing kafka-poc-bootstrap Service after applying poc/01-services.yaml"
if exists sts/kafka-poc; then
  info "REUSE Kafka StatefulSet (never downgrade TLS or reset PVC)"
else
  apply_podspec sts/kafka-poc kbase "$(image_for cp-kafka 8.4.0-1-ubi9 sts/kafka-poc)"
fi
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
ensure svc/schema-registry srsvc
WORKLOAD_IMAGE="$(image_for cp-schema-registry 8.4.0-1-ubi9 deployment/schema-registry)"
apply_podspec deployment/schema-registry sr "$WORKLOAD_IMAGE"
oc rollout status deployment/schema-registry -n "$NS" --timeout=300s
ensure svc/kafka-connect kcsvc
WORKLOAD_IMAGE="$(image_for cp-kafka-connect 8.4.0-1-ubi9 deployment/kafka-connect)"
apply_podspec deployment/kafka-connect kc "$WORKLOAD_IMAGE"
if ! oc rollout status deployment/kafka-connect -n "$NS" --timeout=300s; then
  echo "Kafka Connect not Ready: showing diagnostic logs (not necessarily a probe configuration issue)" >&2
  oc get pods -n "$NS" -l app=kafka-connect -o wide || true
  oc logs -n "$NS" deployment/kafka-connect --tail=100 || true
  die "Kafka Connect failed to become Ready. Inspect configuration and Kafka connectivity."
fi
ensure svc/kafka-rest rpsvc
WORKLOAD_IMAGE="$(image_for cp-kafka-rest 8.4.0-1-ubi9 deployment/kafka-rest)"
apply_podspec deployment/kafka-rest rp "$WORKLOAD_IMAGE"
oc rollout status deployment/kafka-rest -n "$NS" --timeout=300s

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
ensure svc/kafka-ui uisvc
WORKLOAD_IMAGE="$(image_for kafbat-ui a0aaba3 deployment/kafka-ui)"
apply_podspec deployment/kafka-ui ui "$WORKLOAD_IMAGE"
oc rollout status deployment/kafka-ui -n "$NS" --timeout=300s
AUTH="$(oc get deployment kafka-ui -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="AUTH_TYPE")].value}')"
[[ "$AUTH" == LOGIN_FORM ]] || die "Kafbat login missing, refusing Route"
ensure route/kafka-ui uiroute
[[ "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.tls.termination}')" == edge ]] || die "Kafbat Route must be edge"

# Kafka native TLS on 443, using OpenShift passthrough/SNI (not REST Proxy).
ROUTE_PREEXISTED=0
exists route/kafka-poc-external && ROUTE_PREEXISTED=1
ensure svc/kafka-poc-external extsvc
ensure route/kafka-poc-external extroute
[[ "$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.tls.termination}')" == passthrough ]] || die "Kafka Route must be passthrough"
HOST="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.host}')"
[[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Kafka Route hostname"

# Existing Routes are kept deliberately across clean/install cycles.
# Their presence alone does not mean a prior TLS identity was issued.
SERVER_TLS_SECRET="$(oc get secret kafka-poc-external-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
if [[ -z "$SERVER_TLS_SECRET" ]]; then
  # An interrupted install can have CA + client Secrets but no broker Secret.
  # Recover the missing server certificate using the SAME CA, keeping clients valid.
  CLIENT_TLS_SECRET="$(oc get secret kafka-poc-client-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  SIGNING_CA_SECRET="$(oc get secret kafka-poc-ca-signing -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  CURRENT_LISTENERS="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}')"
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
  elif [[ -n "$CLIENT_TLS_SECRET" || "$CURRENT_LISTENERS" == *EXTERNAL* ]]; then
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
LISTENERS="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}')"
ADVERTISED="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_ADVERTISED_LISTENERS")].value}')"
if [[ "$LISTENERS" == *EXTERNAL* && "$ADVERTISED" == *"$HOST:443"* ]]; then
  info "REUSE existing external Kafka listener; no restart"
elif [[ "$LISTENERS" == *EXTERNAL* ]]; then
  die "External listener exists with different advertised hostname; manual review required"
else
  IMAGE="$(image_for cp-kafka 8.4.0-1-ubi9 sts/kafka-poc)"
  FILE="$(render ktls)"
  python3 - "$FILE" "$IMAGE" <<'PY'
import re,pathlib,sys
p=pathlib.Path(sys.argv[1])
s=p.read_text()
s,n=re.subn(r'(?m)^([ \t]*image: )\S+([ \t]*)$',lambda m:m.group(1)+sys.argv[2]+m.group(2),s)
if n!=1: raise SystemExit("Invalid Kafka image field")
p.write_text(s)
PY
  oc apply -n "$NS" -f "$FILE" >/dev/null
  info "Activated Kafka EXTERNAL TLS listener :9094"
fi
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
info "SUCCESS: Kafka + Schema Registry + Connect + REST Proxy + Kafbat + 2 Routes"
oc get sts,deploy,pods,svc,route,pvc -n "$NS"
printf '\nKafbat HTTPS: https://%s\n' "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.host}')"
printf 'Kafka native TLS/mTLS: %s:443\n' "$HOST"
echo "Certificates persist in OpenShift Secrets; no local generated/ files."
