#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
need python3
ensure_service_file kafka-poc-headless "$ROOT/poc/01-services.yaml"
# Both Kafka Services are in the same multi-document YAML.
if ! exists svc/kafka-poc-bootstrap; then apply_manifest "$ROOT/poc/01-services.yaml"; fi

if exists sts/kafka-poc; then
  require_exists secret/kafka-poc-cluster-id
  info "REUSE StatefulSet kafka-poc (no change to listeners or PVC)"
  oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
  exit 0
fi
# Reinstall Kafka without destroying the PVC; preserve existing KRaft identity.
if exists secret/kafka-poc-cluster-id; then
  info "REUSE existing Kafka Cluster ID Secret"
else
  if exists pvc/kafka-data-kafka-poc-0; then
    die "Existing PVC without Cluster ID; no new ID will be generated"
  fi
  CLUSTER_ID="$(python3 -c 'import uuid,base64; print(base64.urlsafe_b64encode(uuid.uuid4().bytes).decode().rstrip("="))')"
  [[ -n "$CLUSTER_ID" ]] || die "Cannot generate Cluster ID"
  oc create secret generic kafka-poc-cluster-id -n "$NS" --from-literal="CLUSTER_ID=$CLUSTER_ID" >/dev/null
  unset CLUSTER_ID
fi
ref="$(image_ref cp-kafka "$CP_TAG")"
render_image "$ROOT/poc/03-statefulset.yaml" "$OUT/kafka-internal.yaml" "$ref"
apply_manifest "$OUT/kafka-internal.yaml"
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
oc wait -n "$NS" --for=condition=Ready pod/kafka-poc-0 --timeout=120s
info "KAFKA_READY"
