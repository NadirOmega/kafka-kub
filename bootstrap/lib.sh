#!/usr/bin/env bash
# Common, safe helpers for the Kafka namespace POC.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NS="${NS:-midlleware}"
REG="${REG:-image-registry.openshift-image-registry.svc:5000}"
CP_TAG="${CP_TAG:-8.4.0-1-ubi9}"
UI_TAG="${UI_TAG:-a0aaba3}"
OUT="$ROOT/bootstrap/generated"
# Explicit opt-in for applying new Deployment configurations on an existing installation.
RECONCILE="${RECONCILE:-0}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-$HOME/.local/run}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export REGISTRY_AUTH_FILE="${REGISTRY_AUTH_FILE:-$HOME/.config/containers/auth.json}"

info() { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "Missing command: $1"; }
check_context() {
  need oc
  [[ "$(oc project -q)" == "$NS" ]] || die "Wrong OpenShift project; run oc project $NS first"
}
exists() { oc get "$1" -n "$NS" -o name >/dev/null 2>&1; }
require_exists() { exists "$1" || die "Required resource missing: $1"; }
wait_deployment() { oc rollout status "deployment/$1" -n "$NS" --timeout=300s; }
apply_manifest() { oc apply -n "$NS" -f "$1"; }

# Preserve existing Services and Deployments unless explicitly requested.
ensure_service_file() {
  local name="$1" file="$2"
  if exists "svc/$name"; then info "REUSE Service $name"; else apply_manifest "$file"; fi
}
ensure_deployment_file() {
  local name="$1" file="$2"
  if exists "deployment/$name"; then
    if [[ "$RECONCILE" == 1 ]]; then
      info "RECONCILE Deployment $name"; apply_manifest "$file"
    else
      info "REUSE Deployment $name (no rollout; RECONCILE=1 to apply desired changes)"
    fi
  else
    apply_manifest "$file"
  fi
  wait_deployment "$name"
}
image_ref() {
  local ref
  ref="$(oc get istag "$1:$2" -n "$NS" -o jsonpath='{.image.dockerImageReference}' 2>/dev/null)" || die "ImageStreamTag missing: $1:$2"
  [[ "$ref" == *@sha256:* ]] || die "Image has no resolved immutable digest: $1:$2"
  printf '%s' "$ref"
}
# Writes generated YAML locally; no changes to Secret or deployed resources.
render_image() {
  local source="$1" destination="$2" image="$3"
  need python3
  mkdir -p "$OUT"
  chmod 700 "$OUT"
  python3 - "$source" "$destination" "$image" <<'PY'
import pathlib, re, sys
src,dst,ref=pathlib.Path(sys.argv[1]),pathlib.Path(sys.argv[2]),sys.argv[3]
data=src.read_text()
data,count=re.subn(r'(?m)^(\s*image: )[^\n]+$', lambda m:m.group(1)+ref, data)
if count != 1: raise SystemExit("Expected exactly one image: line")
dst.write_text(data)
PY
}
