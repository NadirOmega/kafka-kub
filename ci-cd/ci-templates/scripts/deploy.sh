#!/usr/bin/env bash
# Generic namespaced OpenShift manifest deployment. No YAML parser required.
set -Eeuo pipefail
umask 077
mode="$1"; dir="$2"
[[ "$mode" == deploy || "$mode" == dry-run ]] || exit 2
[[ -d "$dir" ]] || { echo "Missing directory: $dir" >&2; exit 1; }
ns="$(oc project -q)"
[[ "$ns" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || exit 1
[[ "$ns" == "${OPENSHIFT_NAMESPACE:-$ns}" ]] || exit 1
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
shopt -s nullglob
files=("$dir"/*.yaml "$dir"/*.yml)
(("${#files[@]}" > 0)) || { echo "No manifests: $dir" >&2; exit 1; }
declare -A done_files
declare -a opts=()
[[ "$mode" == dry-run ]] && opts+=(--dry-run=server)
host="${MANIFEST_EXTERNAL_HOST:-}"
if [[ -n "$host" && ! "$host" =~ ^[a-zA-Z0-9.-]+$ ]]; then exit 1; fi
# Render all before any apply. One Kubernetes object per file is required.
for i in "${!files[@]}"; do
  file="${files[i]}"
  [[ ! -L "$file" && -f "$file" ]] || exit 1
  if grep -q '^---[[:space:]]*$' "$file"; then
    echo "Use one resource per file: $file" >&2; exit 1
  fi
  sed -e "s/namespace: midlleware/namespace: $ns/g" \
      -e "s/\.midlleware\.svc/.$ns.svc/g" \
      -e "s/EXTERNAL_HOST_PLACEHOLDER/$host/g" "$file" > "$tmp/$i.yaml"
  if grep -q EXTERNAL_HOST_PLACEHOLDER "$file" && [[ -z "$host" ]]; then
    echo "Missing MANIFEST_EXTERNAL_HOST" >&2; exit 1
  fi
done
# Hash rendered configuration: deterministic; never print Secret contents.
hash="$(
  for i in "${!files[@]}"; do
    case "${files[i]##*/}" in
      configmap*|secret*) sha256sum < "$tmp/$i.yaml" ;;
    esac
  done | sha256sum | cut -d' ' -f1
)"
for i in "${!files[@]}"; do
  case "${files[i]##*/}" in
    deployment*|statefulset*|daemonset*)
      # Standard PodTemplate layout (metadata at four spaces, spec at four).
      # Use oc patch --local instead of parsing YAML in Bash.
      oc patch --local -f "$tmp/$i.yaml" --type=merge \
        -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"kafka-poc/config-hash\":\"$hash\"}}}}}" \
        -o yaml > "$tmp/workload.yaml"
      mv "$tmp/workload.yaml" "$tmp/$i.yaml"
      if [[ "$mode" == deploy && "${PROTECT_IMAGE_CHANGE:-false}" == true ]]; then
        obj="$(oc create --dry-run=client -n "$ns" -f "$tmp/$i.yaml" -o name)"
        current="$(oc get "$obj" -n "$ns" --ignore-not-found -o jsonpath='{.spec.template.spec.containers[*].image}')"
        desired="$(oc create --dry-run=client -n "$ns" -f "$tmp/$i.yaml" -o jsonpath='{.spec.template.spec.containers[*].image}')"
        [[ -z "$current" || "$current" == "$desired" || "${CONFIRM_KAFKA_IMAGE_UPDATE:-}" == YES ]] || { echo "Image change requires explicit approval" >&2; exit 1; }
      fi
    ;;
  esac
done
apply_group() {
  local group="$1" i name obj current desired
  for i in "${!files[@]}"; do
    [[ -z "${done_files[$i]:-}" ]] || continue
    name="${files[i]##*/}"
    case "$group:$name" in
      rbac:serviceaccount*|rbac:role.yaml|rbac:role.yml|rbac:role-*|binding:rolebinding*|config:secret*|config:configmap*|storage:pvc*|service:service*|workload:deployment*|workload:statefulset*|workload:daemonset*|exposure:route*|exposure:ingress*|other:*) ;;
      *) continue ;;
    esac
    if [[ "$group" == exposure && "$mode" == deploy ]]; then
      obj="$(oc create --dry-run=client -n "$ns" -f "$tmp/$i.yaml" -o name)"
      if [[ -n "$(oc get "$obj" -n "$ns" --ignore-not-found -o name)" ]]; then
        echo "Preserve existing exposure: $obj"
        done_files[$i]=1
        continue
      fi
    fi
    echo "$mode: ${files[i]}"
    oc apply -n "$ns" --validate=strict "${opts[@]}" -f "$tmp/$i.yaml"
    done_files[$i]=1
  done
}
for group in rbac binding config storage service workload; do apply_group "$group"; done
if [[ "$mode" == deploy ]]; then
  for i in "${!files[@]}"; do
    case "${files[i]##*/}" in
      deployment*|statefulset*|daemonset*)
        oc rollout status -n "$ns" "$(oc create --dry-run=client -n "$ns" -f "$tmp/$i.yaml" -o name)" --timeout="${ROLLOUT_TIMEOUT:-300s}" ;;
    esac
  done
fi
apply_group exposure
apply_group other
