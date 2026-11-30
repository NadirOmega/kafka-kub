#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context

cat <<'EOT'
CLEAN (workloads only) will delete:
  StatefulSet: kafka-poc
  Deployments: schema-registry, kafka-connect, kafka-rest, kafka-ui
  Test Job: kafka-external-smoke (if any)

PRESERVED:
  Both OpenShift Routes and their hostnames
  All Services (including Kafka bootstrap/headless/external)
  All Kubernetes Secrets (KRaft ID, TLS, Kafbat login)
  ALL PVCs and Kafka data (including kafka-data-kafka-poc-0)
  ImageStreams / registry images
  Local generated/ certificates and client properties
  Existing Kafka topics, Schema Registry subjects, connector configs
EOT

if [[ "${CONFIRM_CLEAN:-}" != YES ]]; then
  if [[ ! -t 0 ]]; then
    die "Run interactively or set CONFIRM_CLEAN=YES to acknowledge the workload deletion."
  fi
  read -r -p "Type CLEAN to remove only these workloads: " confirm
  [[ "$confirm" == CLEAN ]] || die "Cancelled"
fi

# Validate PVC retention before deleting ANY workload, avoiding partial cleanup.
if exists sts/kafka-poc; then
  retention="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.persistentVolumeClaimRetentionPolicy.whenDeleted}')"
  [[ "$retention" != Delete ]] || die "StatefulSet has PVC retention=Delete: refuse cleanup to protect Kafka data"
fi

for name in kafka-ui kafka-rest kafka-connect schema-registry; do
  if exists "deployment/$name"; then
    oc delete deployment "$name" -n "$NS" --wait=true
  else
    info "SKIP absent deployment/$name"
  fi
done

if exists sts/kafka-poc; then
  oc delete statefulset kafka-poc -n "$NS" --wait=true
  # This is intentional: StatefulSet PVCs are retained by default. Never call oc delete pvc.
else
  info "SKIP absent StatefulSet kafka-poc"
fi

if exists job/kafka-external-smoke; then
  oc delete job kafka-external-smoke -n "$NS" --wait=true
fi

info "CLEAN_OK: only workloads removed. Routes, Services, PVC, Secrets and certificates preserved."
printf 'Reinstall: bash bootstrap/install-all.sh\n'
