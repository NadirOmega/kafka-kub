#!/usr/bin/env bash
# Phase 1 - immutable Kafka identity, Kafbat credentials, Routes, TLS CA and PVC.
# Does NOT create any application StatefulSet/Deployment/Service/ConfigMap.
set -Eeuo pipefail
umask 077
for cmd in oc openssl python3 base64 cmp sed grep; do command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 1; }; done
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
exists(){ oc get "$1" -n "$NS" -o name >/dev/null 2>&1; }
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
    uiroute) route_apply "kafka-ui/public/01-route.yaml" "$resource" ;;
    extroute) route_apply "kafka-external/02-route.yaml" "$resource" ;;
    *) die "Init can only create Routes, got: $id" ;;
  esac
}
info "Initialize permanent Kafka prerequisites in namespace $NS"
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
# Their presence alone does not mean a prior TLS identity was issued.
SERVER_TLS_SECRET="$(oc get secret kafka-poc-external-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
if [[ -z "$SERVER_TLS_SECRET" ]]; then
  # An interrupted install can have CA + client Secrets but no broker Secret.
  # Recover the missing server certificate using the SAME CA, keeping clients valid.
  CLIENT_TLS_SECRET="$(oc get secret kafka-poc-client-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  SIGNING_CA_SECRET="$(oc get secret kafka-poc-ca-signing -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  CURRENT_
for resource in secret/kafka-poc-cluster-id secret/kafbat-ui-auth secret/kafka-poc-external-tls secret/kafka-poc-client-tls secret/kafka-poc-ca-signing route/kafka-ui route/kafka-poc-external pvc/kafka-data-kafka-poc-0; do
  exists "$resource" || die "Missing prerequisite: $resource"
done
info "INIT_OK: persistent PVC, identities, TLS and Routes are ready"
echo "Now run: bash install-2026-11-26/install.sh"
