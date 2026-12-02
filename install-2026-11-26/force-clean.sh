#!/usr/bin/env bash
# Destructive, standalone full reset of THIS Kafka POC in the active OpenShift namespace.
# No common.sh, no bootstrap, no external YAML. Images and namespace are preserved.
set -euo pipefail

command -v oc >/dev/null 2>&1 || { echo "ERROR: oc is required" >&2; exit 1; }
NS="$(oc project -q)"
[[ -n "$NS" && "$NS" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || {
  echo "ERROR: select a valid OpenShift project before running force-clean.sh" >&2
  exit 1
}

cat <<EOF
========================================================
FORCE CLEAN Kafka POC — namespace: $NS

PERMANENTLY DELETE:
  StatefulSet: kafka-poc
  Deployments: kafka-connect, schema-registry, kafka-rest, kafka-ui
  Services: kafka-poc-bootstrap, kafka-poc-headless,
            kafka-poc-external, kafka-connect,
            schema-registry, kafka-rest, kafka-ui
  Routes: kafka-ui, kafka-poc-external
  Secrets: kafka-poc-cluster-id, kafka-poc-external-tls,
           kafka-poc-client-tls, kafka-poc-ca-signing,
           kafbat-ui-auth, kafka-external-smoke-client
  Job: kafka-external-smoke
  ConfigMaps: kafka-config, kafka-connect-config, schema-registry-config,
              kafka-rest-config, kafbat-config
  PVC: kafka-data-kafka-poc-0 — ALL KAFKA TOPICS AND DATA
       kafka-connect-plugins — ALL UPLOADED PLUGINS

KEEP: OpenShift namespace, ImageStreams/images, permissions,
      unrelated application resources
========================================================
EOF

# Explicit namespace-specific confirmation, even when invoked noninteractively.
EXPECTED="FORCE-CLEAN $NS"
if [[ "${CONFIRM_FORCE_CLEAN:-}" != "$EXPECTED" ]]; then
  [[ -t 0 ]] || {
    echo "ERROR: interactive confirmation required; or set CONFIRM_FORCE_CLEAN='$EXPECTED' explicitly." >&2
    exit 1
  }
  read -r -p "Type '$EXPECTED' to permanently reset this Kafka POC: " APPROVAL
  [[ "$APPROVAL" == "$EXPECTED" ]] || { echo "Cancelled; nothing deleted."; exit 1; }
fi

echo "Deleting temporary Kafka test Job..."
oc delete job kafka-external-smoke -n "$NS" --ignore-not-found --wait=true

echo "Deleting application controllers (wait for Kafka Pods to terminate)..."
oc delete deployment kafka-connect schema-registry kafka-rest kafka-ui \
  -n "$NS" --ignore-not-found --wait=true
oc delete statefulset kafka-poc -n "$NS" --ignore-not-found --wait=true

# Wait for StatefulSet-managed pod termination before deleting its PVC.
if oc get pod kafka-poc-0 -n "$NS" >/dev/null 2>&1; then
  oc wait --for=delete pod/kafka-poc-0 -n "$NS" --timeout=180s
fi

echo "Deleting application Routes and Services..."
oc delete route kafka-ui kafka-poc-external -n "$NS" --ignore-not-found --wait=true
oc delete service kafka-poc-bootstrap kafka-poc-headless kafka-poc-external \
  kafka-connect schema-registry kafka-rest kafka-ui \
  -n "$NS" --ignore-not-found --wait=true

echo "Deleting application ConfigMaps..."
oc delete configmap kafka-config kafka-connect-config schema-registry-config \
  kafka-rest-config kafbat-config -n "$NS" --ignore-not-found --wait=true

echo "Deleting Kafka and Kafbat Secrets (including all TLS identities)..."
oc delete secret kafka-poc-cluster-id kafka-poc-external-tls kafka-poc-client-tls \
  kafka-poc-ca-signing kafbat-ui-auth kafka-external-smoke-client \
  -n "$NS" --ignore-not-found --wait=true

echo "Deleting Kafka PVC and ALL stored messages/topics..."
oc delete pvc kafka-data-kafka-poc-0 kafka-connect-plugins -n "$NS" --ignore-not-found --wait=true

# Explicitly check for the expected PVC so a failed deletion cannot be treated as clean.
if oc get pvc kafka-data-kafka-poc-0 -n "$NS" >/dev/null 2>&1; then
  echo "ERROR: Kafka PVC still exists; do not reinstall until it is removed." >&2
  exit 1
fi

if oc get pvc kafka-connect-plugins -n "$NS" >/dev/null 2>&1; then
  echo "ERROR: Kafka Connect plugins PVC still exists." >&2
  exit 1
fi

echo "FORCE_CLEAN_OK: Kafka POC resources, Routes, credentials and data removed from $NS"
echo "The namespace and existing registry images were not touched."
echo "Reinitialize: bash install-2026-11-26/init.sh; then bash install-2026-11-26/install.sh"
