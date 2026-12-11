# Kafka on OpenShift

Kafka KRaft single broker, Schema Registry, Kafka Connect, REST Proxy and Kafbat.
The resource names, PVC and TLS identities are unchanged. Git manifests are the desired state.

Each component directory contains one resource per YAML file named by kind: configmap, secret, pvc, service, deployment/statefulset, route, etc. Additional YAML files in that directory are deployed last. Subdirectories are not scanned. Do not store credentials in Git.

## Deployment
Use the GitLab jobs described in [CI/CD](ci-cd/README.md). Kafka deploy runs scripts/init.sh before applying its manifests. The init preserves existing identities and PVC. Other components are independently deployed. Kafka first, then Schema Registry and Connect, then REST and Kafbat.

## Maintenance
- scripts/export-jks.sh: export client material securely.
- scripts/soft-clean.sh: preserve PVC and secrets.
- scripts/force-clean.sh: destructive; review before execution.
- kafka-connect/upload-plugin.sh: upload connector plugins.

Internal Kafka is PLAINTEXT; external Kafka uses TLS/mTLS passthrough in the checked-in manifests. Single broker, RF=1, not highly available. The Git configuration must be compared with the actual cluster before deployment. No secret values in Git.
