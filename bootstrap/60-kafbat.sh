#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
need openssl

# Credentials persist across clean/reinstalls.
if exists secret/kafbat-ui-auth; then
  info "REUSE Kafbat UI login Secret"
else
  PASSWORD="$(openssl rand -hex 20)"
  oc create secret generic kafbat-ui-auth -n "$NS" \
    --from-literal=username=admin --from-literal="password=$PASSWORD" >/dev/null
  unset PASSWORD
fi
ensure_service_file kafka-ui "$ROOT/kafka-ui/01-service.yaml"
if ! exists deployment/kafka-ui || [[ "$RECONCILE" == 1 ]]; then
  ref="$(image_ref kafbat-ui "$UI_TAG")"
  render_image "$ROOT/kafka-ui/02-deployment.yaml" "$OUT/kafbat.yaml" "$ref"
  ensure_deployment_file kafka-ui "$OUT/kafbat.yaml"
else
  ensure_deployment_file kafka-ui "$ROOT/kafka-ui/02-deployment.yaml"
fi
info "KAFBAT_READY (Login Secret reused)"
