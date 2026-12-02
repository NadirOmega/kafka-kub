#!/usr/bin/env bash
# Soft cleanup only: preserve PVC, TLS Secrets, KRaft identity and Routes.
set -euo pipefail

command -v oc >/dev/null || { echo "oc not found" >&2; exit 1; }
NS="$(oc project -q)"
[[ -n "$NS" ]] || { echo "No OpenShift project selected" >&2; exit 1; }

echo "Namespace: $NS"
echo "DELETE: Kafka StatefulSet, 4 Deployments, 7 Services and 5 application ConfigMaps"
echo "KEEP: Routes, Secrets, TLS certificates, Kafka Cluster ID, PVC/data and images"

# Record the exact PVC identity before deleting anything. Its UID must remain unchanged.
PVC_UID="$(oc get pvc kafka-data-kafka-poc-0 -n "$NS" -o jsonpath='{.metadata.uid}')"
[[ -n "$PVC_UID" ]] || { echo "ERROR: Kafka PVC missing; refusing soft-clean" >&2; exit 1; }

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
# Wait for the broker Pod to release the RWO volume before a reinstall.
if oc get pod kafka-poc-0 -n "$NS" >/dev/null 2>&1; then
  oc wait --for=delete pod/kafka-poc-0 -n "$NS" --timeout=180s
fi

# Services are stateless and will be recreated by install.sh.
# Keep both Routes, which retain their OpenShift hostnames.
for name in kafka-ui kafka-rest kafka-connect schema-registry \
            kafka-poc-external kafka-poc-bootstrap kafka-poc-headless; do
  oc delete service "$name" -n "$NS" --ignore-not-found --wait=true
done

oc delete configmap kafka-config kafka-connect-config schema-registry-config kafka-rest-config kafbat-config \
  -n "$NS" --ignore-not-found --wait=true

# Validate that the SAME PVC survived and is not being deleted.
AFTER_UID="$(oc get pvc kafka-data-kafka-poc-0 -n "$NS" -o jsonpath='{.metadata.uid}')"
[[ "$AFTER_UID" == "$PVC_UID" ]] || {
  echo "ERROR: Kafka PVC identity changed or was removed during soft-clean!" >&2
  exit 1
}
DELETING="$(oc get pvc kafka-data-kafka-poc-0 -n "$NS" -o jsonpath='{.metadata.deletionTimestamp}')"
[[ -z "$DELETING" ]] || {
  echo "ERROR: retained Kafka PVC is marked for deletion; do not reinstall." >&2
  exit 1
}
echo "SOFT_CLEAN_OK: workloads, Services and application ConfigMaps deleted."
echo "Routes, Secrets, TLS certificates, KRaft Cluster ID and PVC/data preserved."
echo "Reinstall (without init): bash install-2026-11-26/install.sh"
