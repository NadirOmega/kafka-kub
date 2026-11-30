#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
ensure_service_file schema-registry "$ROOT/schema-registry/01-service.yaml"
if ! exists deployment/schema-registry || [[ "$RECONCILE" == 1 ]]; then
  ref="$(image_ref cp-schema-registry "$CP_TAG")"
  render_image "$ROOT/schema-registry/02-deployment.yaml" "$OUT/schema-registry.yaml" "$ref"
  ensure_deployment_file schema-registry "$OUT/schema-registry.yaml"
else
  ensure_deployment_file schema-registry "$ROOT/schema-registry/02-deployment.yaml"
fi
info "SCHEMA_REGISTRY_READY"
