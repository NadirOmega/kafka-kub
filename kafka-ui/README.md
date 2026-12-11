# Kafbat UI
The GitLab deploy-kafbat job verifies the existing login Secret and LOGIN_FORM configuration before deployment. Kafka init prepares the durable credentials and Route. The Route uses edge TLS; verify access and authentication from an authorized client. A ready pod is not proof of correct authentication or public reachability. Do not expose this service without enterprise approval; prefer SSO and network restrictions for production.
Manifests: configmap.yaml, service.yaml, deployment.yaml, route.yaml.
