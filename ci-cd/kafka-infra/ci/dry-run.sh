#!/usr/bin/env bash
set -euo pipefail
HOST=$(oc get route kafka-poc-external --ignore-not-found -o jsonpath='{.spec.host}')
HOST=${HOST:-${KAFKA_EXTERNAL_HOST:-}}
[[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || { echo 'Missing valid Kafka external hostname'; exit 1; }
for file in kafka-broker/00-configmap.yaml kafka-broker/01-services.yaml kafka-broker/external-service.yaml kafka-broker/03-statefulset.yaml schema-registry/00-configmap.yaml schema-registry/01-service.yaml schema-registry/02-deployment.yaml kafka-connect/00-configmap.yaml kafka-connect/01-pvc-plugins.yaml kafka-connect/01-service.yaml kafka-connect/02-deployment.yaml kafka-rest/00-configmap.yaml kafka-rest/01-service.yaml kafka-rest/02-deployment.yaml kafka-ui/00-configmap.yaml kafka-ui/01-service.yaml kafka-ui/02-deployment.yaml; do
  echo "Dry run: $file"
  sed -e "s/namespace: midlleware/namespace: $OPENSHIFT_NAMESPACE/g" -e "s/\\.midlleware\\.svc/.$OPENSHIFT_NAMESPACE.svc/g" -e "s/EXTERNAL_HOST_PLACEHOLDER/$HOST/g" "$file" | oc apply -n "$OPENSHIFT_NAMESPACE" --dry-run=server --validate=strict -f -
done
