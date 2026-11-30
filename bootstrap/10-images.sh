#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
need skopeo
mkdir -p "$XDG_RUNTIME_DIR" "$(dirname "$REGISTRY_AUTH_FILE")"
chmod 700 "$XDG_RUNTIME_DIR"

# Reuse existing ImageStreamTags (unless FORCE_IMAGES=1).
images=(cp-kafka cp-schema-registry cp-kafka-connect cp-kafka-rest)
todo=()
for image in "${images[@]}"; do
  if [[ "${FORCE_IMAGES:-0}" == 1 ]] || ! image_ref "$image" "$CP_TAG" >/dev/null 2>&1; then
    todo+=("$image")
  else
    info "REUSE image $image:$CP_TAG"
  fi
done
if [[ "${FORCE_IMAGES:-0}" == 1 ]] || ! image_ref kafbat-ui "$UI_TAG" >/dev/null 2>&1; then
  todo+=(kafbat-ui)
else
  info "REUSE image kafbat-ui:$UI_TAG"
fi
if (( ${#todo[@]} == 0 )); then info "IMAGES_REUSED"; exit 0; fi

if [[ "${DOCKERHUB_LOGIN:-0}" == 1 ]]; then
  skopeo login --authfile "$REGISTRY_AUTH_FILE" docker.io
fi
oc whoami -t | skopeo login --authfile "$REGISTRY_AUTH_FILE" \
  -u "$(oc whoami)" --password-stdin "$REG"

for image in "${todo[@]}"; do
  if [[ "$image" == kafbat-ui ]]; then
    src="docker.io/kafbat/kafka-ui:$UI_TAG"
    tag="$UI_TAG"
  else
    src="docker.io/confluentinc/$image:$CP_TAG"
    tag="$CP_TAG"
  fi
  info "Mirroring $src"
  skopeo --insecure-policy copy \
    --src-authfile "$REGISTRY_AUTH_FILE" --dest-authfile "$REGISTRY_AUTH_FILE" \
    "docker://$src" "docker://$REG/$NS/$image:$tag"
  image_ref "$image" "$tag" >/dev/null
done
info "IMAGES_READY"
