#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
ensure_service_file kafka-connect "$ROOT/kafka-connect/01-service.yaml"
if ! exists deployment/kafka-connect || [[ "$RECONCILE" == 1 ]]; then
  ref="$(image_ref cp-kafka-connect "$CP_TAG")"
  render_image "$ROOT/kafka-connect/02-deployment.yaml" "$OUT/kafka-connect.yaml" "$ref"
  ensure_deployment_file kafka-connect "$OUT/kafka-connect.yaml"
else
  ensure_deployment_file kafka-connect "$ROOT/kafka-connect/02-deployment.yaml"
fi
info "KAFKA_CONNECT_READY"
