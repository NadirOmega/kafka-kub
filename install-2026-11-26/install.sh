#!/usr/bin/env bash
# One entrypoint: install/reinstall all components in a TARGET namespace.
# Never delete PVCs, KRaft Cluster ID, Routes or TLS Secrets.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

info() { printf '\n==> %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
exists() { ocn get "$1" -o name >/dev/null 2>&1; }
require() { exists "$1" || die "Missing prerequisite $1"; }
ensure_yaml() {
  local resource="$1" file="$2"
  if exists "$resource"; then
    info "REUSE $resource"
  else
    deploy "$file"
  fi
}
ensure_component() {
  local name="$1" file="$2"
  ensure_yaml "svc/$name" "$name/01-service.yaml"
  ensure_yaml "deployment/$name" "$file"
  ocn rollout status "deployment/$name" --timeout=300s
}
info "Target namespace: $TARGET_NS (source image namespace: midlleware)"
oc get storageclass gp3 >/dev/null || die "StorageClass gp3 missing"

# Kafka uses ONE durable KRaft ID. Never reuse the historical POC ID for a NEW PVC.
if exists pvc/kafka-data-kafka-poc-0 && ! exists secret/kafka-poc-cluster-id; then
  die "PVC exists but Cluster ID Secret is missing; restore it first"
fi
if ! exists secret/kafka-poc-cluster-id; then
  ID="$(python3 -c 'import uuid,base64; print(base64.urlsafe_b64encode(uuid.uuid4().bytes).decode().rstrip("="))')"
  ocn create secret generic kafka-poc-cluster-id --from-literal="CLUSTER_ID=$ID" >/dev/null
  unset ID
  info "New Kafka Cluster ID created once"
else
  info "REUSE Kafka Cluster ID Secret"
fi
# Both Kafka services are in a single manifest. Apply only if either is missing.
if ! exists svc/kafka-poc-bootstrap || ! exists svc/kafka-poc-headless; then
  deploy poc/01-services.yaml
else
  info "REUSE Kafka bootstrap + headless Services"
fi
if ! exists sts/kafka-poc; then
  # The historical Kafka manifest uses a digest from the shared image registry.
  deploy poc/03-statefulset.yaml
else
  info "REUSE existing StatefulSet kafka-poc (no implicit rollback of TLS)"
fi
ocn rollout status sts/kafka-poc --timeout=300s

info "Schema Registry / Connect / REST Proxy"
ensure_component schema-registry schema-registry/02-deployment.yaml
ensure_component kafka-connect kafka-connect/02-deployment.yaml
ensure_component kafka-rest kafka-rest/02-deployment.yaml

info "Kafbat UI (login credentials kept across reinstalls)"
if ! exists secret/kafbat-ui-auth; then
  PASS="$(openssl rand -hex 20)"
  ocn create secret generic kafbat-ui-auth \
    --from-literal=username=admin --from-literal="password=$PASS" >/dev/null
  unset PASS
else
  info "REUSE Kafbat auth Secret"
fi
ensure_component kafka-ui kafka-ui/02-deployment.yaml
auth="$(ocn get deployment kafka-ui -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="AUTH_TYPE")].value}')"
[[ "$auth" == LOGIN_FORM ]] || die "Refusing UI Route without LOGIN_FORM"
if exists route/kafka-ui; then
  info "REUSE Kafbat HTTPS Route (preserve hostname)"
else
  deploy kafka-ui/public/01-route.yaml
fi
ui_mode="$(ocn get route kafka-ui -o jsonpath='{.spec.tls.termination}')"
[[ "$ui_mode" == edge ]] || die "Kafbat Route must be TLS edge"

info "Kafka native TCP/TLS over passthrough Route :443"
if exists secret/kafka-poc-external-tls; then
  info "REUSE existing broker TLS certificate Secret"
  # Recreating a StatefulSet after clean must restore EXTERNAL/9094
  if ! exists svc/kafka-poc-external; then deploy kafka-external/01-service.yaml; fi
  require route/kafka-poc-external
  mode="$(ocn get route kafka-poc-external -o jsonpath='{.spec.tls.termination}')"
  [[ "$mode" == passthrough ]] || die "Kafka Route must be passthrough"
  HOST="$(ocn get route kafka-poc-external -o jsonpath='{.spec.host}')"
  [[ -n "$HOST" && "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Kafka Route hostname"
  TEMP="$(mktemp -d)"
  trap 'rm -rf "$TEMP"' EXIT
  ocn get secret kafka-poc-external-tls -o jsonpath='{.data.server\.p12}' | base64 -d > "$TEMP/server.p12"
  STOREPASS="$(ocn get secret kafka-poc-external-tls -o jsonpath='{.data.keystore-password}' | base64 -d)"
  [[ -s "$TEMP/server.p12" && -n "$STOREPASS" ]] || die "Broker TLS Secret incomplete"
  export STOREPASS
  openssl pkcs12 -in "$TEMP/server.p12" -passin env:STOREPASS -clcerts -nokeys > "$TEMP/server.crt"
  unset STOREPASS
  openssl x509 -in "$TEMP/server.crt" -noout -checkhost "$HOST" | grep -q 'does match' || die "Certificate SAN does not match Route; explicit TLS rotation required"
  openssl x509 -in "$TEMP/server.crt" -noout -checkend 0 >/dev/null || die "TLS certificate expired; rotate explicitly"
  listeners="$(ocn get sts kafka-poc -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}')"
  advertised="$(ocn get sts kafka-poc -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_ADVERTISED_LISTENERS")].value}')"
  if [[ "$listeners" == *EXTERNAL* && "$advertised" == *"$HOST:443"* ]]; then
    info "REUSE existing TLS listener (no StatefulSet restart)"
  else
    IMAGE="$(ocn get sts kafka-poc -o jsonpath='{.spec.template.spec.containers[0].image}')"
    python3 - "$ROOT/kafka-external/statefulset.template.yaml" "$TEMP/statefulset.yaml" "$TARGET_NS" "$HOST" "$IMAGE" <<'PY'
import pathlib, re, sys
source, dest, namespace, host, image = sys.argv[1:]
data = pathlib.Path(source).read_text()
data = data.replace("namespace: midlleware", "namespace: "+namespace)
data = data.replace(".midlleware.svc", "."+namespace+".svc")
data = data.replace("EXTERNAL_HOST_PLACEHOLDER", host)
data, count = re.subn(r"(?m)^(\s*image: )[^\n]+$", lambda m: m.group(1)+image, data)
if count != 1: raise SystemExit("Unexpected container image count")
pathlib.Path(dest).write_text(data)
PY
    ocn apply -f "$TEMP/statefulset.yaml"
    ocn rollout status sts/kafka-poc --timeout=300s
  fi
else
  # Initial generation only: the existing 26-Nov installer generates JKS and PKCS12
  # for Python/Java/MuleSoft. Do not silently rotate previously generated materials.
  if exists route/kafka-poc-external || exists svc/kafka-poc-external; then
    die "Partial external TLS setup detected. Restore original Secret instead of generating new certificates."
  fi
  # A previous generation on disk is evidence of an existing TLS identity.
  # Never silently mint a new CA when the Secret has disappeared.
  if [[ -d "$ROOT/install-2026-11-26/generated/$TARGET_NS" ]] && \
     [[ -n "$(find "$ROOT/install-2026-11-26/generated/$TARGET_NS" -mindepth 1 -maxdepth 1 -type d -print -quit)" ]]; then
    die "Historical TLS certificates exist locally but broker Secret is missing. Restore the original Secret first."
  fi
  info "First-time TLS setup (CA, server/client certs, PKCS12, JKS, Route)"
  TARGET_NS="$TARGET_NS" bash "$ROOT/install-2026-11-26/install-external.sh"
fi

info "FINAL INVENTORY"
ocn get sts,deploy,pods,svc,route,pvc
echo "INSTALL_OK — Kafka TLS :443 and Kafbat HTTPS Route"
echo "UI Route: $(ocn get route kafka-ui -o jsonpath='{.spec.host}')"
echo "Kafka Route: $(ocn get route kafka-poc-external -o jsonpath='{.spec.host}')"
