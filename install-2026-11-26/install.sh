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
  if [[ "$resource" == route/* ]] && exists "$resource"; then
    info "REUSE $resource (Route hostname preserved)"
    return
  fi
  file="$(render "$id")"
  oc apply -n "$NS" -f "$file" >/dev/null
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
  oc apply -n "$NS" -f "$file" >/dev/null
  info "APPLY $resource"
}

apply_config(){
  local id="$1" file
  file="$(render "$id")"
  oc apply -n "$NS" -f "$file" >/dev/null
  sha256sum "$file" | cut -d' ' -f1
}
require(){
  exists "$1" || die "Missing prerequisite $1. Run bash install-2026-11-26/init.sh first."
}
info "Install Kafka workloads from component YAML and ConfigMaps in namespace $NS"
for r in secret/kafka-poc-cluster-id secret/kafbat-ui-auth secret/kafka-poc-external-tls secret/kafka-poc-client-tls route/kafka-ui route/kafka-poc-external pvc/kafka-data-kafka-poc-0; do require "$r"; done
HOST="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.host}')"
[[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Kafka Route hostname"
[[ "$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.tls.termination}')" == passthrough ]] || die "Kafka Route must be passthrough"
[[ "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.tls.termination}')" == edge ]] || die "Kafbat Route must be edge"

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
KCFG_HASH="$(apply_config kcfg)"
[[ "$(oc get cm kafka-config -n "$NS" -o jsonpath='{.data.KAFKA_NODE_ID}')" == 1 ]] || die "Kafka node.id changed: refusing to start on existing PVC"
[[ "$(oc get cm kafka-config -n "$NS" -o jsonpath='{.data.KAFKA_LOG_DIRS}')" == /var/lib/kafka/data/kafka-logs ]] || die "Kafka log directory changed: refusing to start on existing PVC"
[[ "$(oc get cm kafka-config -n "$NS" -o jsonpath='{.data.KAFKA_PROCESS_ROLES}')" == broker,controller ]] || die "Kafka KRaft roles changed: review required"
oc get cm kafka-config -n "$NS" -o jsonpath='{.data.KAFKA_ADVERTISED_LISTENERS}' | grep -Fq "$HOST:443" || die "Kafka advertised listener hostname does not match Route"

# The same multi-document file contains the headless and bootstrap Services.
ensure svc/kafka-poc-headless head
require svc/kafka-poc-bootstrap
ensure svc/kafka-poc-external extsvc
IMAGE="$(image_for cp-kafka 8.4.0-1-ubi9 sts/kafka-poc)"
if exists sts/kafka-poc; then
  CURRENT_IMAGE="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].image}')"
  approve_kafka_image_change "$CURRENT_IMAGE" "$IMAGE"
fi
apply_podspec sts/kafka-poc ktls "$IMAGE" "$KCFG_HASH"
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s

SRCFG_HASH="$(apply_config srcfg)"
ensure svc/schema-registry srsvc
IMAGE="$(image_for cp-schema-registry 8.4.0-1-ubi9 deployment/schema-registry)"
apply_podspec deployment/schema-registry sr "$IMAGE" "$SRCFG_HASH"
oc rollout status deployment/schema-registry -n "$NS" --timeout=300s

ensure pvc/kafka-connect-plugins kcpvc
KCCFG_HASH="$(apply_config kccfg)"
ensure svc/kafka-connect kcsvc
IMAGE="$(image_for cp-kafka-connect 8.4.0-1-ubi9 deployment/kafka-connect)"
apply_podspec deployment/kafka-connect kc "$IMAGE" "$KCCFG_HASH"
if ! oc rollout status deployment/kafka-connect -n "$NS" --timeout=300s; then
  oc get pods -n "$NS" -l app=kafka-connect -o wide || true
  oc logs deployment/kafka-connect -n "$NS" --tail=100 || true
  die "Kafka Connect not ready"
fi

RPCFG_HASH="$(apply_config rpcfg)"
ensure svc/kafka-rest rpsvc
IMAGE="$(image_for cp-kafka-rest 8.4.0-1-ubi9 deployment/kafka-rest)"
apply_podspec deployment/kafka-rest rp "$IMAGE" "$RPCFG_HASH"
oc rollout status deployment/kafka-rest -n "$NS" --timeout=300s

UICFG_HASH="$(apply_config uicfg)"
ensure svc/kafka-ui uisvc
IMAGE="$(image_for kafbat-ui a0aaba3 deployment/kafka-ui)"
apply_podspec deployment/kafka-ui ui "$IMAGE" "$UICFG_HASH"
oc rollout status deployment/kafka-ui -n "$NS" --timeout=300s
[[ "$(oc get cm kafbat-config -n "$NS" -o jsonpath='{.data.AUTH_TYPE}')" == LOGIN_FORM ]] || die "Kafbat login must remain enabled"

info "INSTALL_OK: StatefulSet, 4 Deployments, 5 ConfigMaps and Services applied"
oc get sts,deploy,pods,svc,route,pvc -n "$NS"
printf '\nKafbat HTTPS: https://%s\n' "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.host}')"
printf 'Kafka external TLS/mTLS: %s:443\n' "$HOST"
