#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
for tool in oc python3 openssl; do need "$tool"; done
oc get storageclass gp3 >/dev/null || die "StorageClass gp3 missing"

# This install is namespace-scoped. Existing workloads are reused by default.
for kind in pods services secrets deployments statefulsets persistentvolumeclaims; do
  allowed="$(oc auth can-i create "$kind" -n "$NS")"
  [[ "$allowed" == yes ]] || warn "Cannot create $kind in $NS; installation may be limited"
done

# Important data-safety invariant: do not format an existing Kafka PVC with a new Cluster ID.
if exists pvc/kafka-data-kafka-poc-0 && ! exists secret/kafka-poc-cluster-id; then
  die "Kafka PVC exists but its Cluster ID Secret is missing. Restore the original ID before proceeding."
fi
info "PREFLIGHT_OK: namespace=$NS, gp3; existing components will be reused"
