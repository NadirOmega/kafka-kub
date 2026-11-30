#!/usr/bin/env bash
# Standalone cleanup: no common.sh, no lib.sh, no dependencies except oc.
set -euo pipefail

command -v oc >/dev/null || { echo "oc not found" >&2; exit 1; }
NS="$(oc project -q)"
[[ -n "$NS" ]] || { echo "No OpenShift project selected" >&2; exit 1; }

echo "Namespace: $NS"
echo "DELETE: StatefulSet kafka-poc, Deployments kafka-ui/kafka-rest/kafka-connect/schema-registry"
echo "KEEP: Routes, Services, Secrets, TLS certificates, PVCs, Kafka data, images"

# Check the PVC retention policy BEFORE deleting anything.
if oc get sts kafka-poc -n "$NS" >/dev/null 2>&1; then
  retention="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.persistentVolumeClaimRetentionPolicy.whenDeleted}')"
  [[ "$retention" != Delete ]] || {
    echo "STOP: StatefulSet would delete PVCs (whenDeleted=Delete)" >&2
    exit 1
  }
fi

if [[ "${CONFIRM_CLEAN:-}" != YES ]]; then
  [[ -t 0 ]] || { echo "Noninteractive: set CONFIRM_CLEAN=YES" >&2; exit 1; }
  read -r -p "Type CLEAN to confirm: " answer
  [[ "$answer" == CLEAN ]] || { echo "Cancelled"; exit 1; }
fi

for name in kafka-ui kafka-rest kafka-connect schema-registry; do
  oc delete deployment "$name" -n "$NS" --ignore-not-found --wait=true
done
oc delete statefulset kafka-poc -n "$NS" --ignore-not-found --wait=true

echo "CLEAN_OK: Routes, Services, Secrets, certificates and PVCs preserved"
if [[ "$NS" == midlleware ]]; then
  echo "Reinstall in midlleware: bash bootstrap/install-all.sh"
else
  echo "Reinstall: bash install-2026-11-26/install.sh"
fi
