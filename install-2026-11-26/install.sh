#!/usr/bin/env bash
# Kafka / OpenShift — UNE commande d'installation, manifests YAML versionnes comme source unique.
# Pas de dependance aux anciens scripts bootstrap. Conserve PVC, Routes et Secrets TLS.
set -Eeuo pipefail
umask 077
for cmd in oc python3 sed sha256sum cut base64 openssl grep; do
  command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 1; }
done
NS="$(oc project -q)"
[[ "$NS" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { echo "Invalid current namespace" >&2; exit 1; }
HOST=EXTERNAL_HOST_PLACEHOLDER
MODE="${1:-all}"
case "$MODE" in all|kafka|schema-registry|kafka-connect|kafka-rest|kafbat|dry-run) ;; *) echo "Unknown component: $MODE" >&2; exit 2;; esac
[[ -z "${OPENSHIFT_NAMESPACE:-}" || "$NS" == "$OPENSHIFT_NAMESPACE" ]] || { echo "Namespace mismatch" >&2; exit 1; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
info(){ printf '\n==> %s\n' "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
exists(){ local result; result="$(oc get "$1" -n "$NS" --ignore-not-found -o name)" || die "Cannot read $1"; [[ -n "$result" ]]; }
apply_file(){
  if [[ "$MODE" == dry-run ]]; then
    oc apply -n "$NS" --dry-run=server --validate=strict -f "$1" >&2
  else
    oc apply -n "$NS" -f "$1" >/dev/null
  fi
}
# Every resource is rendered from a tracked repository YAML: no embedded manifests.
# The same Kafka multi-document Service YAML creates headless + bootstrap Services.
render(){
  local id="$1"
  local source_file file
  case "$id" in
    head|boot) source_file="$ROOT/kafka-broker/01-services.yaml" ;;
    kcfg) source_file="$ROOT/kafka-broker/00-configmap.yaml" ;;
    srcfg) source_file="$ROOT/schema-registry/00-configmap.yaml" ;;
    kccfg) source_file="$ROOT/kafka-connect/00-configmap.yaml" ;;
    rpcfg) source_file="$ROOT/kafka-rest/00-configmap.yaml" ;;
    uicfg) source_file="$ROOT/kafka-ui/00-configmap.yaml" ;;
    kbase) source_file="$ROOT/kafka-broker/03-statefulset.yaml" ;;
    srsvc) source_file="$ROOT/schema-registry/01-service.yaml" ;;
    sr) source_file="$ROOT/schema-registry/02-deployment.yaml" ;;
    kcpvc) source_file="$ROOT/kafka-connect/01-pvc-plugins.yaml" ;;
    kcsvc) source_file="$ROOT/kafka-connect/01-service.yaml" ;;
    kc) source_file="$ROOT/kafka-connect/02-deployment.yaml" ;;
    rpsvc) source_file="$ROOT/kafka-rest/01-service.yaml" ;;
    rp) source_file="$ROOT/kafka-rest/02-deployment.yaml" ;;
    uisvc) source_file="$ROOT/kafka-ui/01-service.yaml" ;;
    ui) source_file="$ROOT/kafka-ui/02-deployment.yaml" ;;
    uiroute) source_file="$ROOT/kafka-ui/public/01-route.yaml" ;;
    extsvc) source_file="$ROOT/kafka-broker/external-service.yaml" ;;
    extroute) source_file="$ROOT/kafka-broker/external-route.yaml" ;;
    ktls) source_file="$ROOT/kafka-broker/03-statefulset.yaml" ;;
    *) die "Unknown manifest id: $id" ;;
  esac
  [[ -s "$source_file" ]] || die "Missing repository manifest: $source_file"
  file="$TMP/$id.yaml"
  sed -e "s/namespace: midlleware/namespace: $NS/g" \
      -e "s/\\.midlleware\\.svc/.$NS.svc/g" \
      -e "s/EXTERNAL_HOST_PLACEHOLDER/$HOST/g" "$source_file" > "$file"
  printf '%s\n' "$file"
}
ensure(){
  local resource="$1" id="$2" file
  # Preserve assigned OpenShift Route hostnames; never recreate them implicitly.
  if [[ "$MODE" != dry-run && "$resource" == route/* ]] && exists "$resource"; then
    info "REUSE $resource (Route hostname preserved)"
    return
  fi
  file="$(render "$id")"
  apply_file "$file"
  info "APPLY $resource from manifest $id"
}
# The Git-tracked manifest is the only source of the desired image.
# Do not reuse the image running in the cluster; that would prevent upgrades.
image_for(){
  local image="$1" tag="$2" workload="$3" id file
  case "$workload" in
    sts/kafka-poc) id=ktls ;;
    deployment/schema-registry) id=sr ;;
    deployment/kafka-connect) id=kc ;;
    deployment/kafka-rest) id=rp ;;
    deployment/kafka-ui) id=ui ;;
    *) die "Unrecognized workload for image resolution: $workload" ;;
  esac
  file="$(render "$id")"
  python3 - "$file" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
images=re.findall(r'(?m)^\s+image:\s+(\S+)\s*$',s)
if len(images)!=1 or images[0].startswith(('EXTERNAL_', '<')):
    raise SystemExit("ERROR: manifest must contain exactly one valid container image")
print(images[0])
PY
}
approve_kafka_image_change(){
  local current="$1" desired="$2" expected
  [[ -z "$current" || "$current" == "$desired" ]] && return 0
  echo "WARNING: Kafka broker image change (rolling restart / downtime on single broker)" >&2
  echo "Current: $current" >&2
  echo "Desired (Git): $desired" >&2
  [[ "${CONFIRM_KAFKA_IMAGE_UPDATE:-}" == YES ]] && return 0
  if [[ ! -t 0 ]]; then
    die "Kafka image change not approved. Set CONFIRM_KAFKA_IMAGE_UPDATE=YES after review."
  fi
  read -r -p "Type UPDATE-KAFKA-IMAGE to approve broker image change: " expected
  [[ "$expected" == UPDATE-KAFKA-IMAGE ]] || die "Kafka image change cancelled"
}
apply_podspec(){
  local resource="$1" id="$2" image="$3" config_hash="$4" file
  # Always reconcile application Deployments from their actual YAML files.
  # Kafka StatefulSet remains explicitly protected against downgrading TLS.
  file="$(render "$id")"
  python3 - "$file" "$image" "$config_hash" <<'PY'
import re,pathlib,sys
p=pathlib.Path(sys.argv[1])
s=p.read_text()
s,n=re.subn(r'(?m)^([ \t]*image: )\S+([ \t]*)$',lambda m:m.group(1)+sys.argv[2]+m.group(2),s)
if n!=1: raise SystemExit("ERROR: unexpected image line")
if "    spec:\n" not in s: raise SystemExit("Missing Pod template spec")
s=s.replace("    spec:\n", '      annotations:\n        kafka-poc/config-hash: "'+sys.argv[3]+'"\n    spec:\n',1)
p.write_text(s)
PY
  apply_file "$file"
  info "APPLY $resource"
}

apply_config(){
  local id="$1" file
  file="$(render "$id")"
  apply_file "$file"
  sha256sum "$file" | cut -d' ' -f1
}
require(){
  exists "$1" || die "Missing prerequisite $1. Run bash install-2026-11-26/init.sh first."
}
deploy_kafka(){
  info "Install Kafka workloads from component YAML and ConfigMaps in namespace $NS"
  for r in secret/kafka-poc-cluster-id secret/kafka-poc-external-tls secret/kafka-poc-client-tls route/kafka-poc-external pvc/kafka-data-kafka-poc-0; do require "$r"; done
  HOST="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.host}')"
  [[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Kafka Route hostname"
  [[ "$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.tls.termination}')" == passthrough ]] || die "Kafka Route must be passthrough"
  
  # Check the hostname still matches the pre-existing TLS server identity without altering it.
  oc get secret kafka-poc-external-tls -n "$NS" -o 'jsonpath={.data.server\.p12}' | base64 -d > "$TMP/server.p12"
  STORE_PASS="$(oc get secret kafka-poc-external-tls -n "$NS" -o 'jsonpath={.data.keystore-password}' | base64 -d)"
  [[ -n "$STORE_PASS" && -s "$TMP/server.p12" ]] || die "Invalid TLS server Secret"
  export STORE_PASS
  openssl pkcs12 -in "$TMP/server.p12" -passin env:STORE_PASS -clcerts -nokeys > "$TMP/server.crt"
  unset STORE_PASS
  openssl x509 -in "$TMP/server.crt" -noout -checkhost "$HOST" | grep -q 'does match' || die "TLS certificate hostname and Route mismatch"
  openssl x509 -in "$TMP/server.crt" -noout -checkend 0 >/dev/null || die "TLS server certificate expired; rotate explicitly"
  
  # Keep the Kafka volume identity and storage contract stable across soft cleans.
  [[ "$(oc get pvc kafka-data-kafka-poc-0 -n "$NS" -o jsonpath='{.spec.storageClassName}')" == gp3 ]] || die "Unexpected Kafka PVC StorageClass"
  # Validate desired config before modifying any live ConfigMap.
  local cfg
  cfg="$(render kcfg)"
  oc create --dry-run=client -f "$cfg" -o json | python3 -c 'import json,sys
d=json.load(sys.stdin)["data"]
expected={"KAFKA_NODE_ID":"1","KAFKA_LOG_DIRS":"/var/lib/kafka/data/kafka-logs","KAFKA_PROCESS_ROLES":"broker,controller","KAFKA_LISTENER_NAME_EXTERNAL_SSL_CLIENT_AUTH":"required"}
for k,v in expected.items():
    if d.get(k)!=v: raise SystemExit("Unsafe Kafka configuration: "+k)
if "EXTERNAL://"+sys.argv[1]+":443" not in d.get("KAFKA_ADVERTISED_LISTENERS","").split(","): raise SystemExit("Route/listener mismatch")
  ' "$HOST"
  IMAGE="$(image_for cp-kafka 8.4.0-1-ubi9 sts/kafka-poc)"
  if exists sts/kafka-poc; then
    CURRENT_IMAGE="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].image}')"
    approve_kafka_image_change "$CURRENT_IMAGE" "$IMAGE"
  fi
  KCFG_HASH="$(apply_config kcfg)"
  ensure svc/kafka-poc-headless head
  require svc/kafka-poc-bootstrap
  ensure svc/kafka-poc-external extsvc
  apply_podspec sts/kafka-poc ktls "$IMAGE" "$KCFG_HASH"
  oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
}
deploy_sr(){
  SRCFG_HASH="$(apply_config srcfg)"
  ensure svc/schema-registry srsvc
  IMAGE="$(image_for cp-schema-registry 8.4.0-1-ubi9 deployment/schema-registry)"
  apply_podspec deployment/schema-registry sr "$IMAGE" "$SRCFG_HASH"
  oc rollout status deployment/schema-registry -n "$NS" --timeout=300s
}
deploy_connect(){
  ensure pvc/kafka-connect-plugins kcpvc
  KCCFG_HASH="$(apply_config kccfg)"
  ensure svc/kafka-connect kcsvc
  IMAGE="$(image_for cp-kafka-connect 8.4.0-1-ubi9 deployment/kafka-connect)"
  apply_podspec deployment/kafka-connect kc "$IMAGE" "$KCCFG_HASH"
  if ! oc rollout status deployment/kafka-connect -n "$NS" --timeout=1000s; then
    oc get pods -n "$NS" -l app=kafka-connect -o wide || true
      die "Kafka Connect not ready"
  fi
}
deploy_rest(){
  RPCFG_HASH="$(apply_config rpcfg)"
  ensure svc/kafka-rest rpsvc
  IMAGE="$(image_for cp-kafka-rest 8.4.0-1-ubi9 deployment/kafka-rest)"
  apply_podspec deployment/kafka-rest rp "$IMAGE" "$RPCFG_HASH"
  oc rollout status deployment/kafka-rest -n "$NS" --timeout=300s
}
deploy_ui(){
  oc create --dry-run=client -f "$(render uicfg)" -o json | python3 -c 'import json,sys; assert json.load(sys.stdin)["data"].get("AUTH_TYPE") == "LOGIN_FORM", "Kafbat login must remain enabled"'
  UICFG_HASH="$(apply_config uicfg)"
  ensure svc/kafka-ui uisvc
  IMAGE="$(image_for kafbat-ui a0aaba3 deployment/kafka-ui)"
  apply_podspec deployment/kafka-ui ui "$IMAGE" "$UICFG_HASH"
  oc rollout status deployment/kafka-ui -n "$NS" --timeout=300s
  [[ "$(oc get cm kafbat-config -n "$NS" -o jsonpath='{.data.AUTH_TYPE}')" == LOGIN_FORM ]] || die "Kafbat login must remain enabled"
}
dry_run(){
  # Obtain the real hostname from the existing Route, or simulate its creation.
  HOST="$(oc get route kafka-poc-external -n "$NS" --ignore-not-found -o jsonpath='{.spec.host}')"
  if [[ -z "$HOST" ]]; then
    HOST="$(oc apply -n "$NS" --dry-run=server --validate=strict -f "$(render extroute)" -o jsonpath='{.spec.host}')"
    HOST="${HOST:-${KAFKA_EXTERNAL_HOST:-}}"
  fi
  [[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "No Route hostname returned; set KAFKA_EXTERNAL_HOST"
  ensure route/kafka-poc-external extroute
  ensure route/kafka-ui uiroute
  KCFG_HASH="$(apply_config kcfg)"
  ensure svc/kafka-poc-headless head
  ensure svc/kafka-poc-external extsvc
  apply_podspec sts/kafka-poc ktls "$(image_for cp-kafka unused sts/kafka-poc)" "$KCFG_HASH"
  SRCFG_HASH="$(apply_config srcfg)"
  ensure svc/schema-registry srsvc
  apply_podspec deployment/schema-registry sr "$(image_for cp-schema-registry unused deployment/schema-registry)" "$SRCFG_HASH"
  ensure pvc/kafka-connect-plugins kcpvc
  KCCFG_HASH="$(apply_config kccfg)"
  ensure svc/kafka-connect kcsvc
  apply_podspec deployment/kafka-connect kc "$(image_for cp-kafka-connect unused deployment/kafka-connect)" "$KCCFG_HASH"
  RPCFG_HASH="$(apply_config rpcfg)"
  ensure svc/kafka-rest rpsvc
  apply_podspec deployment/kafka-rest rp "$(image_for cp-kafka-rest unused deployment/kafka-rest)" "$RPCFG_HASH"
  UICFG_HASH="$(apply_config uicfg)"
  ensure svc/kafka-ui uisvc
  apply_podspec deployment/kafka-ui ui "$(image_for kafbat-ui unused deployment/kafka-ui)" "$UICFG_HASH"
}
ready(){ oc rollout status "$1" -n "$NS" --timeout=1000s; }
broker_ready(){ ready sts/kafka-poc; }
case "$MODE" in
  dry-run) dry_run ;;
  kafka) deploy_kafka ;;
  schema-registry) broker_ready; deploy_sr ;;
  kafka-connect) broker_ready; deploy_connect ;;
  kafka-rest) broker_ready; ready deployment/schema-registry; deploy_rest ;;
  kafbat) broker_ready; ready deployment/schema-registry; ready deployment/kafka-connect; require secret/kafbat-ui-auth; require route/kafka-ui; deploy_ui ;;
  all)
    deploy_kafka
    deploy_sr
    deploy_connect
    deploy_rest
    require secret/kafbat-ui-auth
    require route/kafka-ui
    deploy_ui
    ;;
esac
info "SUCCESS: $MODE"
