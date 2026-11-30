#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
ensure_service_file kafka-rest "$ROOT/kafka-rest/01-service.yaml"
if ! exists deployment/kafka-rest || [[ "$RECONCILE" == 1 ]]; then
  ref="$(image_ref cp-kafka-rest "$CP_TAG")"
  render_image "$ROOT/kafka-rest/02-deployment.yaml" "$OUT/kafka-rest.yaml" "$ref"
  ensure_deployment_file kafka-rest "$OUT/kafka-rest.yaml"
else
  ensure_deployment_file kafka-rest "$ROOT/kafka-rest/02-deployment.yaml"
fi
info "KAFKA_REST_READY"
