#!/usr/bin/env bash
# Clean workloads in TARGET_NS only. Preserve Routes, Secrets, Services, PVC, certs.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
cat <<EOF
CLEAN TARGET: $TARGET_NS
DELETE: Kafka StatefulSet kafka-poc, four Deployments (schema-registry,
        kafka-connect, kafka-rest, kafka-ui).
PRESERVE: all PVC/data, Kafka Cluster ID, all Secrets/TLS certificates,
          Services, Routes and their hostnames, images, local generated/.
EOF
# Preflight the StatefulSet PVC retention policy BEFORE removing anything.
if [[ -n "$(ocn get sts kafka-poc --ignore-not-found -o name)" ]]; then
  retention="$(ocn get sts kafka-poc -o jsonpath='{.spec.persistentVolumeClaimRetentionPolicy.whenDeleted}')"
  [[ "$retention" != Delete ]] || { echo "STOP: PVC retention policy whenDeleted=Delete" >&2; exit 1; }
fi
if [[ "${CONFIRM_CLEAN:-}" != YES ]]; then
  [[ -t 0 ]] || { echo "Use CONFIRM_CLEAN=YES for noninteractive cleanup" >&2; exit 1; }
  read -r -p "Type CLEAN to remove only workloads: " confirm
  [[ "$confirm" == CLEAN ]] || { echo "Cancelled"; exit 1; }
fi
for name in kafka-ui kafka-rest kafka-connect schema-registry; do
  if [[ -n "$(ocn get deployment "$name" --ignore-not-found -o name)" ]]; then
    ocn delete deployment "$name" --wait=true
  fi
done
if [[ -n "$(ocn get sts kafka-poc --ignore-not-found -o name)" ]]; then
  ocn delete sts kafka-poc --wait=true
fi
echo "CLEAN_OK: Routes, Services, Secrets, certificates and Kafka PVC preserved"
echo "To reinstall: bash install-2026-11-26/install.sh"
