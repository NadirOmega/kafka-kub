#!/usr/bin/env bash
# Sourced after login; no persistent writes.
MANIFEST_EXTERNAL_HOST="$(oc get route kafka-poc-external --ignore-not-found -o jsonpath='{.spec.host}')"
if [[ -z "$MANIFEST_EXTERNAL_HOST" ]]; then
  [[ "${DEPLOY_MODE:-deploy}" == dry-run ]] || { echo "Run Kafka init first" >&2; exit 1; }
  MANIFEST_EXTERNAL_HOST="$(oc apply --dry-run=server --validate=strict -n "$(oc project -q)" -f <(sed "s/namespace: midlleware/namespace: $(oc project -q)/g" kafka-broker/route-external.yaml) -o jsonpath='{.spec.host}')"
  MANIFEST_EXTERNAL_HOST="${MANIFEST_EXTERNAL_HOST:-${KAFKA_EXTERNAL_HOST:-}}"
fi
[[ "$MANIFEST_EXTERNAL_HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || { echo "Missing external hostname" >&2; exit 1; }
printf '%s\n' "$MANIFEST_EXTERNAL_HOST"
