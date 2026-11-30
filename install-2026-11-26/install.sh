#!/usr/bin/env bash
# Kafka / OpenShift — INSTALLATION AUTONOME (aucun autre .sh ou YAML requis).
# Utilise les images existantes du registre OpenShift; conserve PVC/Routes/Secrets.
set -Eeuo pipefail
umask 077
for cmd in oc openssl python3 sed base64; do
  command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 1; }
done
NS="$(oc project -q)"
[[ "$NS" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { echo "Invalid current namespace" >&2; exit 1; }
RECONCILE="$(printenv RECONCILE || echo 0)"
CERT_DAYS="$(printenv CERT_DAYS || echo 365)"
[[ "$CERT_DAYS" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid CERT_DAYS" >&2; exit 1; }
REG=image-registry.openshift-image-registry.svc:5000
SOURCE_NS=midlleware
HOST=EXTERNAL_HOST_PLACEHOLDER
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
info(){ printf '\n==> %s\n' "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
exists(){ oc get "$1" -n "$NS" -o name >/dev/null 2>&1; }
render(){
  local id="$1"
  local file="$TMP/$id.yaml"
  "manifest_$id" | sed -e "s/namespace: midlleware/namespace: $NS/g" \
    -e "s/\.midlleware\.svc/.$NS.svc/g" \
    -e "s/EXTERNAL_HOST_PLACEHOLDER/$HOST/g" > "$file"
  printf '%s\n' "$file"
}
ensure(){
  local resource="$1" id="$2" file
  if exists "$resource"; then
    info "REUSE $resource"
  else
    file="$(render "$id")"
    oc apply -n "$NS" -f "$file" >/dev/null
    info "APPLY $resource"
  fi
}
image_for(){
  local image="$1" tag="$2" workload="$3" sha ns
  if exists "$workload"; then
    oc get "$workload" -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].image}'
    return
  fi
  for ns in "$NS" "$SOURCE_NS"; do
    sha="$(oc get "istag/$image:$tag" -n "$ns" -o jsonpath='{.image.metadata.name}' 2>/dev/null || true)"
    if [[ "$sha" =~ ^sha256:[a-f0-9]{64}$ ]]; then
      printf '%s/%s/%s@%s' "$REG" "$ns" "$image" "$sha"
      return
    fi
  done
  die "Missing ImageStreamTag $image:$tag. Import the image before installation."
}
apply_podspec(){
  local resource="$1" id="$2" image="$3" file
  if exists "$resource" && [[ "$RECONCILE" != 1 ]] && [[ "$resource" != deployment/kafka-connect ]]; then
    info "REUSE $resource"
    return
  fi
  file="$(render "$id")"
  python3 - "$file" "$image" <<'PY'
import re,pathlib,sys
p=pathlib.Path(sys.argv[1])
s=p.read_text()
s,n=re.subn(r'(?m)^([ \t]*image: )\S+([ \t]*)$',lambda m:m.group(1)+sys.argv[2]+m.group(2),s)
if n!=1: raise SystemExit("ERROR: unexpected image line")
p.write_text(s)
PY
  oc apply -n "$NS" -f "$file" >/dev/null
  info "APPLY $resource"
}

manifest_head() {
cat <<'__KAFKA_YAML_head__'
apiVersion: v1
kind: Service
metadata:
  name: kafka-poc-headless
  namespace: midlleware
spec:
  clusterIP: None
  publishNotReadyAddresses: true
  selector:
    app: kafka-poc
  ports:
    - name: kafka
      port: 9092
      targetPort: kafka
    - name: controller
      port: 9093
      targetPort: controller
__KAFKA_YAML_head__
}

manifest_boot() {
cat <<'__KAFKA_YAML_boot__'
apiVersion: v1
kind: Service
metadata:
  name: kafka-poc-bootstrap
  namespace: midlleware
spec:
  type: ClusterIP
  selector:
    app: kafka-poc
  ports:
    - name: kafka
      port: 9092
      targetPort: kafka
__KAFKA_YAML_boot__
}

manifest_kbase() {
cat <<'__KAFKA_YAML_kbase__'
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: kafka-poc
  namespace: midlleware
spec:
  serviceName: kafka-poc-headless
  replicas: 1
  selector:
    matchLabels:
      app: kafka-poc
  template:
    metadata:
      labels:
        app: kafka-poc
    spec:
      containers:
        - name: kafka
          # Immutable reference: verified successfully pulled in this cluster.
          image: image-registry.openshift-image-registry.svc:5000/midlleware/cp-kafka@sha256:a4787948e5cf6da543fd639f62ac0a60b74d20af18a08a2b4367a087e5945107
          imagePullPolicy: IfNotPresent
          ports:
            - name: kafka
              containerPort: 9092
            - name: controller
              containerPort: 9093
          env:
            - name: CLUSTER_ID
              valueFrom:
                secretKeyRef:
                  name: kafka-poc-cluster-id
                  key: CLUSTER_ID
            - name: KAFKA_NODE_ID
              value: "1"
            - name: KAFKA_PROCESS_ROLES
              value: "broker,controller"
            - name: KAFKA_LISTENERS
              value: "INTERNAL://0.0.0.0:9092,CONTROLLER://0.0.0.0:9093"
            - name: KAFKA_ADVERTISED_LISTENERS
              value: "INTERNAL://kafka-poc-0.kafka-poc-headless.midlleware.svc:9092"
            - name: KAFKA_LISTENER_SECURITY_PROTOCOL_MAP
              value: "INTERNAL:PLAINTEXT,CONTROLLER:PLAINTEXT"
            - name: KAFKA_INTER_BROKER_LISTENER_NAME
              value: "INTERNAL"
            - name: KAFKA_CONTROLLER_LISTENER_NAMES
              value: "CONTROLLER"
            - name: KAFKA_CONTROLLER_QUORUM_VOTERS
              value: "1@kafka-poc-0.kafka-poc-headless.midlleware.svc:9093"
            # Separate Kafka logs from the filesystem root (ext4 lost+found).
            # Kafka storage formatter creates this directory on the existing PVC.
            - name: KAFKA_LOG_DIRS
              value: "/var/lib/kafka/data/kafka-logs"
            - name: KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR
              value: "1"
            - name: KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR
              value: "1"
            - name: KAFKA_TRANSACTION_STATE_LOG_MIN_ISR
              value: "1"
            - name: KAFKA_DEFAULT_REPLICATION_FACTOR
              value: "1"
            - name: KAFKA_MIN_INSYNC_REPLICAS
              value: "1"
          # Startup and readiness check the container listener, not HTTP APIs.
          # This avoids false errors from authenticated endpoints during startup.
          # Functional API checks are performed by bootstrap/90-tests.sh.
          startupProbe:
            tcpSocket:
              port: kafka
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
          readinessProbe:
            tcpSocket:
              port: kafka
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests:
              cpu: 500m
              memory: 2Gi
            limits:
              cpu: "2"
              memory: 4Gi
          volumeMounts:
            - name: kafka-data
              mountPath: /var/lib/kafka/data
  volumeClaimTemplates:
    - metadata:
        name: kafka-data
      spec:
        accessModes:
          - ReadWriteOnce
        storageClassName: gp3
        resources:
          requests:
            storage: 10Gi
__KAFKA_YAML_kbase__
}

manifest_srsvc() {
cat <<'__KAFKA_YAML_srsvc__'
apiVersion: v1
kind: Service
metadata:
  name: schema-registry
  namespace: midlleware
spec:
  type: ClusterIP
  selector:
    app: schema-registry
  ports:
    - name: http
      port: 8081
      targetPort: http
__KAFKA_YAML_srsvc__
}

manifest_sr() {
cat <<'__KAFKA_YAML_sr__'
# POC only: one replica, plaintext traffic inside the cluster.
# Image tag must be replaced with the registry-resolved digest once verified on OpenShift.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: schema-registry
  namespace: midlleware
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: schema-registry
  template:
    metadata:
      labels:
        app: schema-registry
    spec:
      # Avoid Kubernetes injecting SCHEMA_REGISTRY_PORT from the Service name.
      # Confluent's configure script treats that deprecated variable as fatal.
      enableServiceLinks: false
      containers:
        - name: schema-registry
          image: image-registry.openshift-image-registry.svc:5000/midlleware/cp-schema-registry:8.4.0-1-ubi9
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8081
          env:
            - name: SCHEMA_REGISTRY_HOST_NAME
              value: schema-registry
            - name: SCHEMA_REGISTRY_LISTENERS
              value: http://0.0.0.0:8081
            - name: SCHEMA_REGISTRY_KAFKASTORE_BOOTSTRAP_SERVERS
              value: PLAINTEXT://kafka-poc-bootstrap:9092
            - name: SCHEMA_REGISTRY_KAFKASTORE_TOPIC
              value: _schemas
            - name: SCHEMA_REGISTRY_KAFKASTORE_TOPIC_REPLICATION_FACTOR
              value: "1"
          # Startup and readiness check the container listener, not HTTP APIs.
          # This avoids false errors from authenticated endpoints during startup.
          # Functional API checks are performed by bootstrap/90-tests.sh.
          startupProbe:
            tcpSocket:
              port: http
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
          readinessProbe:
            tcpSocket:
              port: http
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests:
              cpu: 250m
              memory: 512Mi
            limits:
              cpu: "1"
              memory: 1Gi
__KAFKA_YAML_sr__
}

manifest_kcsvc() {
cat <<'__KAFKA_YAML_kcsvc__'
apiVersion: v1
kind: Service
metadata:
  name: kafka-connect
  namespace: midlleware
spec:
  type: ClusterIP
  selector:
    app: kafka-connect
  ports:
    - name: http
      port: 8083
      targetPort: http
__KAFKA_YAML_kcsvc__
}

manifest_kc() {
cat <<'__KAFKA_YAML_kc__'
# POC : Kafka Connect distributed mode with one worker, no connector plugins added.
# Internal Kafka topics auto-created with RF=1 for the existing one-broker POC.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: kafka-connect
  namespace: midlleware
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: kafka-connect
  template:
    metadata:
      labels:
        app: kafka-connect
    spec:
      # Prevent Kubernetes service env vars such as KAFKA_CONNECT_PORT
      # from interfering with Confluent image setup scripts.
      enableServiceLinks: false
      containers:
        - name: kafka-connect
          image: image-registry.openshift-image-registry.svc:5000/midlleware/cp-kafka-connect:8.4.0-1-ubi9
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8083
          env:
            - name: CONNECT_BOOTSTRAP_SERVERS
              value: kafka-poc-bootstrap:9092
            - name: CONNECT_GROUP_ID
              value: kafka-connect-poc
            - name: CONNECT_CONFIG_STORAGE_TOPIC
              value: kafka-connect-poc-configs
            - name: CONNECT_OFFSET_STORAGE_TOPIC
              value: kafka-connect-poc-offsets
            - name: CONNECT_STATUS_STORAGE_TOPIC
              value: kafka-connect-poc-status
            - name: CONNECT_CONFIG_STORAGE_REPLICATION_FACTOR
              value: "1"
            - name: CONNECT_OFFSET_STORAGE_REPLICATION_FACTOR
              value: "1"
            - name: CONNECT_STATUS_STORAGE_REPLICATION_FACTOR
              value: "1"
            - name: CONNECT_OFFSET_STORAGE_PARTITIONS
              value: "3"
            - name: CONNECT_STATUS_STORAGE_PARTITIONS
              value: "3"
            - name: CONNECT_KEY_CONVERTER
              value: org.apache.kafka.connect.json.JsonConverter
            - name: CONNECT_VALUE_CONVERTER
              value: org.apache.kafka.connect.json.JsonConverter
            - name: CONNECT_KEY_CONVERTER_SCHEMAS_ENABLE
              value: "false"
            - name: CONNECT_VALUE_CONVERTER_SCHEMAS_ENABLE
              value: "false"
            - name: CONNECT_REST_PORT
              value: "8083"
            # Bind REST explicitly to the Pod IP (not only localhost).
            - name: CONNECT_LISTENERS
              value: "http://0.0.0.0:8083"
            - name: CONNECT_REST_ADVERTISED_HOST_NAME
              value: kafka-connect
            - name: CONNECT_PLUGIN_PATH
              value: /usr/share/java
          # Startup and readiness check the container listener, not HTTP APIs.
          # This avoids false errors from authenticated endpoints during startup.
          # Functional API checks are performed by bootstrap/90-tests.sh.
          # Connect may initialise Kafka internal topics before REST is bound.
          startupProbe:
            tcpSocket:
              port: 8083
            initialDelaySeconds: 30
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
          # Checks the worker HTTP API after the startup probe succeeds.
          readinessProbe:
            httpGet:
              path: /connectors
              port: 8083
              scheme: HTTP
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests:
              cpu: 250m
              memory: 1Gi
            limits:
              cpu: "2"
              memory: 2Gi
__KAFKA_YAML_kc__
}

manifest_rpsvc() {
cat <<'__KAFKA_YAML_rpsvc__'
apiVersion: v1
kind: Service
metadata:
  name: kafka-rest
  namespace: midlleware
spec:
  type: ClusterIP
  selector:
    app: kafka-rest
  ports:
    - name: http
      port: 8082
      targetPort: http
__KAFKA_YAML_rpsvc__
}

manifest_rp() {
cat <<'__KAFKA_YAML_rp__'
# Kafka REST Proxy 8.4 POC: internal-only HTTP and single replica.
# Reference by OpenShift tag until the imported image digest is recorded.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: kafka-rest
  namespace: midlleware
spec:
  replicas: 1
  selector:
    matchLabels:
      app: kafka-rest
  template:
    metadata:
      labels:
        app: kafka-rest
    spec:
      # Avoid injected KAFKA_REST_PORT from the same-named Kubernetes Service.
      enableServiceLinks: false
      containers:
        - name: kafka-rest
          image: image-registry.openshift-image-registry.svc:5000/midlleware/cp-kafka-rest:8.4.0-1-ubi9
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8082
          env:
            - name: KAFKA_REST_HOST_NAME
              value: kafka-rest
            - name: KAFKA_REST_LISTENERS
              value: http://0.0.0.0:8082
            - name: KAFKA_REST_BOOTSTRAP_SERVERS
              value: kafka-poc-bootstrap:9092
            - name: KAFKA_REST_SCHEMA_REGISTRY_URL
              value: http://schema-registry:8081
          # Startup and readiness check the container listener, not HTTP APIs.
          # This avoids false errors from authenticated endpoints during startup.
          # Functional API checks are performed by bootstrap/90-tests.sh.
          startupProbe:
            tcpSocket:
              port: http
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
          readinessProbe:
            tcpSocket:
              port: http
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests:
              cpu: 250m
              memory: 512Mi
            limits:
              cpu: "1"
              memory: 1Gi
__KAFKA_YAML_rp__
}

manifest_uisvc() {
cat <<'__KAFKA_YAML_uisvc__'
apiVersion: v1
kind: Service
metadata:
  name: kafka-ui
  namespace: midlleware
spec:
  type: ClusterIP
  selector:
    app: kafka-ui
  ports:
    - name: http
      port: 8080
      targetPort: http
__KAFKA_YAML_uisvc__
}

manifest_ui() {
cat <<'__KAFKA_YAML_ui__'
# POC ONLY: the official Kafbat UI image is not verified as Red Hat UBI.
# POC: enable Kafbat login form before use through the HTTPS Route.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: kafka-ui
  namespace: midlleware
spec:
  replicas: 1
  selector:
    matchLabels:
      app: kafka-ui
  template:
    metadata:
      labels:
        app: kafka-ui
    spec:
      enableServiceLinks: false
      containers:
        - name: kafka-ui
          image: image-registry.openshift-image-registry.svc:5000/midlleware/kafbat-ui:a0aaba3
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8080
          env:
            - name: SERVER_PORT
              value: "8080"
            - name: KAFKA_CLUSTERS_0_NAME
              value: kafka-poc
            - name: KAFKA_CLUSTERS_0_BOOTSTRAPSERVERS
              value: kafka-poc-bootstrap:9092
            - name: KAFKA_CLUSTERS_0_SCHEMAREGISTRY
              value: http://schema-registry:8081
            - name: KAFKA_CLUSTERS_0_KAFKACONNECT_0_NAME
              value: connect-poc
            - name: KAFKA_CLUSTERS_0_KAFKACONNECT_0_ADDRESS
              value: http://kafka-connect:8083
            - name: AUTH_TYPE
              value: LOGIN_FORM
            - name: SPRING_SECURITY_USER_NAME
              valueFrom:
                secretKeyRef:
                  name: kafbat-ui-auth
                  key: username
            - name: SPRING_SECURITY_USER_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: kafbat-ui-auth
                  key: password
            - name: DYNAMIC_CONFIG_ENABLED
              value: "false"
          # Startup and readiness check the container listener, not HTTP APIs.
          # This avoids false errors from authenticated endpoints during startup.
          # Functional API checks are performed by bootstrap/90-tests.sh.
          startupProbe:
            tcpSocket:
              port: http
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
          readinessProbe:
            tcpSocket:
              port: http
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests:
              cpu: 200m
              memory: 512Mi
            limits:
              cpu: "1"
              memory: 1536Mi
__KAFKA_YAML_ui__
}

manifest_uiroute() {
cat <<'__KAFKA_YAML_uiroute__'
# Apply separately AFTER Kafbat UI login authentication has been verified.
# OpenShift will assign a host when spec.host is omitted.
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: kafka-ui
  namespace: midlleware
spec:
  to:
    kind: Service
    name: kafka-ui
    weight: 100
  port:
    targetPort: http
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
__KAFKA_YAML_uiroute__
}

manifest_extsvc() {
cat <<'__KAFKA_YAML_extsvc__'
# POC Kafka native TCP over TLS; points to the future EXTERNAL listener.
# Do not use until a TLS listener and client certificate authentication are configured.
apiVersion: v1
kind: Service
metadata:
  name: kafka-poc-external
  namespace: midlleware
spec:
  type: ClusterIP
  selector:
    app: kafka-poc
  ports:
    - name: kafka-tls
      port: 9094
      targetPort: 9094
      protocol: TCP
__KAFKA_YAML_extsvc__
}

manifest_extroute() {
cat <<'__KAFKA_YAML_extroute__'
# Exposes Kafka's native TLS listener over TCP/443 with SNI.
# No HTTP/HTTPS protocol is used by the Kafka client.
# Do not apply until the broker listener has TLS and client authentication enabled.
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: kafka-poc-external
  namespace: midlleware
spec:
  to:
    kind: Service
    name: kafka-poc-external
  port:
    targetPort: kafka-tls
  tls:
    termination: passthrough
__KAFKA_YAML_extroute__
}

manifest_ktls() {
cat <<'__KAFKA_YAML_ktls__'
# DO NOT APPLY DIRECTLY: use kafka-external/prepare.sh to inject the Route host.
# POC: extra TLS listener is protected by required mTLS client certificates.
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: kafka-poc
  namespace: midlleware
spec:
  serviceName: kafka-poc-headless
  replicas: 1
  selector:
    matchLabels:
      app: kafka-poc
  template:
    metadata:
      labels:
        app: kafka-poc
    spec:
      containers:
        - name: kafka
          # Immutable reference: verified successfully pulled in this cluster.
          image: image-registry.openshift-image-registry.svc:5000/midlleware/cp-kafka@sha256:a4787948e5cf6da543fd639f62ac0a60b74d20af18a08a2b4367a087e5945107
          imagePullPolicy: IfNotPresent
          ports:
            - name: kafka
              containerPort: 9092
            - name: controller
              containerPort: 9093
            - name: kafka-tls
              containerPort: 9094
          env:
            - name: CLUSTER_ID
              valueFrom:
                secretKeyRef:
                  name: kafka-poc-cluster-id
                  key: CLUSTER_ID
            - name: KAFKA_NODE_ID
              value: "1"
            - name: KAFKA_PROCESS_ROLES
              value: "broker,controller"
            - name: KAFKA_LISTENERS
              value: "INTERNAL://0.0.0.0:9092,CONTROLLER://0.0.0.0:9093,EXTERNAL://0.0.0.0:9094"
            - name: KAFKA_ADVERTISED_LISTENERS
              value: "INTERNAL://kafka-poc-0.kafka-poc-headless.midlleware.svc:9092,EXTERNAL://EXTERNAL_HOST_PLACEHOLDER:443"
            - name: KAFKA_LISTENER_SECURITY_PROTOCOL_MAP
              value: "INTERNAL:PLAINTEXT,CONTROLLER:PLAINTEXT,EXTERNAL:SSL"
            - name: KAFKA_INTER_BROKER_LISTENER_NAME
              value: "INTERNAL"
            - name: KAFKA_CONTROLLER_LISTENER_NAMES
              value: "CONTROLLER"
            - name: KAFKA_CONTROLLER_QUORUM_VOTERS
              value: "1@kafka-poc-0.kafka-poc-headless.midlleware.svc:9093"
            # TLS for external clients only; internal Kafka remains PLAINTEXT.
            - name: KAFKA_LISTENER_NAME_EXTERNAL_SSL_KEYSTORE_TYPE
              value: PKCS12
            - name: KAFKA_LISTENER_NAME_EXTERNAL_SSL_KEYSTORE_LOCATION
              value: /etc/kafka/external-tls/server.p12
            - name: KAFKA_LISTENER_NAME_EXTERNAL_SSL_KEYSTORE_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: kafka-poc-external-tls
                  key: keystore-password
            - name: KAFKA_LISTENER_NAME_EXTERNAL_SSL_TRUSTSTORE_TYPE
              value: PEM
            - name: KAFKA_LISTENER_NAME_EXTERNAL_SSL_TRUSTSTORE_LOCATION
              value: /etc/kafka/external-tls/ca.crt
            - name: KAFKA_LISTENER_NAME_EXTERNAL_SSL_CLIENT_AUTH
              value: required
            # Separate Kafka logs from the filesystem root (ext4 lost+found).
            # Kafka storage formatter creates this directory on the existing PVC.
            - name: KAFKA_LOG_DIRS
              value: "/var/lib/kafka/data/kafka-logs"
            - name: KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR
              value: "1"
            - name: KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR
              value: "1"
            - name: KAFKA_TRANSACTION_STATE_LOG_MIN_ISR
              value: "1"
            - name: KAFKA_DEFAULT_REPLICATION_FACTOR
              value: "1"
            - name: KAFKA_MIN_INSYNC_REPLICAS
              value: "1"
          # Startup and readiness check the container listener, not HTTP APIs.
          # This avoids false errors from authenticated endpoints during startup.
          # Functional API checks are performed by bootstrap/90-tests.sh.
          startupProbe:
            tcpSocket:
              port: kafka
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
          readinessProbe:
            tcpSocket:
              port: kafka
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests:
              cpu: 500m
              memory: 2Gi
            limits:
              cpu: "2"
              memory: 4Gi
          volumeMounts:
            - name: kafka-data
              mountPath: /var/lib/kafka/data
            - name: external-tls
              mountPath: /etc/kafka/external-tls
              readOnly: true
      volumes:
        - name: external-tls
          secret:
            secretName: kafka-poc-external-tls
  volumeClaimTemplates:
    - metadata:
        name: kafka-data
      spec:
        accessModes:
          - ReadWriteOnce
        storageClassName: gp3
        resources:
          requests:
            storage: 10Gi
__KAFKA_YAML_ktls__
}


info "Installation namespace=$NS"
oc get storageclass gp3 >/dev/null || die "StorageClass gp3 missing"

# KRaft ID remains tied to the same PVC.
if exists pvc/kafka-data-kafka-poc-0 && ! exists secret/kafka-poc-cluster-id; then
  die "Kafka PVC exists but Cluster ID Secret is missing. Restore the original ID."
fi
if ! exists secret/kafka-poc-cluster-id; then
  ID="$(python3 -c 'import uuid,base64;print(base64.urlsafe_b64encode(uuid.uuid4().bytes).decode().rstrip("="))')"
  oc create secret generic kafka-poc-cluster-id -n "$NS" --from-literal="CLUSTER_ID=$ID" >/dev/null
  unset ID
fi
ensure svc/kafka-poc-headless head
ensure svc/kafka-poc-bootstrap boot
if exists sts/kafka-poc; then
  info "REUSE Kafka StatefulSet (never downgrade TLS or reset PVC)"
else
  apply_podspec sts/kafka-poc kbase "$(image_for cp-kafka 8.4.0-1-ubi9 sts/kafka-poc)"
fi
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
ensure svc/schema-registry srsvc
WORKLOAD_IMAGE="$(image_for cp-schema-registry 8.4.0-1-ubi9 deployment/schema-registry)"
apply_podspec deployment/schema-registry sr "$WORKLOAD_IMAGE"
oc rollout status deployment/schema-registry -n "$NS" --timeout=300s
ensure svc/kafka-connect kcsvc
WORKLOAD_IMAGE="$(image_for cp-kafka-connect 8.4.0-1-ubi9 deployment/kafka-connect)"
apply_podspec deployment/kafka-connect kc "$WORKLOAD_IMAGE"
if ! oc rollout status deployment/kafka-connect -n "$NS" --timeout=300s; then
  echo "Kafka Connect not Ready: showing diagnostic logs (not necessarily a probe configuration issue)" >&2
  oc get pods -n "$NS" -l app=kafka-connect -o wide || true
  oc logs -n "$NS" deployment/kafka-connect --tail=100 || true
  die "Kafka Connect failed to become Ready. Inspect configuration and Kafka connectivity."
fi
ensure svc/kafka-rest rpsvc
WORKLOAD_IMAGE="$(image_for cp-kafka-rest 8.4.0-1-ubi9 deployment/kafka-rest)"
apply_podspec deployment/kafka-rest rp "$WORKLOAD_IMAGE"
oc rollout status deployment/kafka-rest -n "$NS" --timeout=300s

# Existing Kafbat credentials are durable. Never rotate them on reinstall.
# --ignore-not-found distinguishes absence from forbidden/API failures.
UI_SECRET_NAME="$(oc get secret kafbat-ui-auth -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
if [[ "$UI_SECRET_NAME" == kafbat-ui-auth ]]; then
  info "REUSE existing Kafbat Secret: kafbat-ui-auth (credentials unchanged)"
else
  PASS="$(openssl rand -hex 20)"
  if oc create secret generic kafbat-ui-auth -n "$NS" \
      --from-literal=username=admin --from-literal="password=$PASS" >/dev/null; then
    info "CREATED Kafbat login Secret"
  else
    # Race-safe: another process might have created it while installing.
    [[ "$(oc get secret kafbat-ui-auth -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')" == kafbat-ui-auth ]] \
      || die "Unable to create or read Kafbat Secret"
    info "REUSE Kafbat Secret created concurrently"
  fi
  unset PASS
fi
# Check the expected keys, without printing their credentials.
for KEY in username password; do
  KEY_PRESENT="$(oc get secret kafbat-ui-auth -n "$NS" -o "go-template={{if index .data \"$KEY\"}}yes{{end}}")"
  [[ "$KEY_PRESENT" == yes ]] || die "Existing Secret kafbat-ui-auth lacks key '$KEY'; restore its original values before installation."
done
ensure svc/kafka-ui uisvc
WORKLOAD_IMAGE="$(image_for kafbat-ui a0aaba3 deployment/kafka-ui)"
apply_podspec deployment/kafka-ui ui "$WORKLOAD_IMAGE"
oc rollout status deployment/kafka-ui -n "$NS" --timeout=300s
AUTH="$(oc get deployment kafka-ui -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="AUTH_TYPE")].value}')"
[[ "$AUTH" == LOGIN_FORM ]] || die "Kafbat login missing, refusing Route"
ensure route/kafka-ui uiroute
[[ "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.tls.termination}')" == edge ]] || die "Kafbat Route must be edge"

# Kafka native TLS on 443, using OpenShift passthrough/SNI (not REST Proxy).
ROUTE_PREEXISTED=0
exists route/kafka-poc-external && ROUTE_PREEXISTED=1
ensure svc/kafka-poc-external extsvc
ensure route/kafka-poc-external extroute
[[ "$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.tls.termination}')" == passthrough ]] || die "Kafka Route must be passthrough"
HOST="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.host}')"
[[ "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Kafka Route hostname"

# Existing Routes are kept deliberately across clean/install cycles.
# Their presence alone does not mean a prior TLS identity was issued.
SERVER_TLS_SECRET="$(oc get secret kafka-poc-external-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
if [[ -z "$SERVER_TLS_SECRET" ]]; then
  # An interrupted install can have CA + client Secrets but no broker Secret.
  # Recover the missing server certificate using the SAME CA, keeping clients valid.
  CLIENT_TLS_SECRET="$(oc get secret kafka-poc-client-tls -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  SIGNING_CA_SECRET="$(oc get secret kafka-poc-ca-signing -n "$NS" --ignore-not-found -o jsonpath='{.metadata.name}')"
  CURRENT_LISTENERS="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}')"
  REUSE_CA=0
  if [[ -n "$SIGNING_CA_SECRET" ]]; then
    info "RECOVER: use original signing CA from secret/kafka-poc-ca-signing"
    oc get secret kafka-poc-ca-signing -n "$NS" -o 'jsonpath={.data.ca\.crt}' | base64 -d > "$TMP/ca.crt"
    oc get secret kafka-poc-ca-signing -n "$NS" -o 'jsonpath={.data.ca\.key}' | base64 -d > "$TMP/ca.key"
    [[ -s "$TMP/ca.crt" && -s "$TMP/ca.key" ]] || die "Signing CA Secret incomplete. Restore its original data."
    # Verify the key genuinely belongs to this CA without displaying either.
    openssl x509 -in "$TMP/ca.crt" -noout -checkend 0 >/dev/null || die "Signing CA certificate expired."
    openssl x509 -in "$TMP/ca.crt" -pubkey -noout | openssl pkey -pubin -outform DER > "$TMP/ca-cert-pub.der"
    openssl pkey -in "$TMP/ca.key" -pubout -outform DER > "$TMP/ca-key-pub.der"
    cmp -s "$TMP/ca-cert-pub.der" "$TMP/ca-key-pub.der" || die "Signing CA certificate and private key do not match."
    if [[ -n "$CLIENT_TLS_SECRET" ]]; then
      oc get secret kafka-poc-client-tls -n "$NS" -o 'jsonpath={.data.ca\.crt}' | base64 -d > "$TMP/client-ca.crt"
      [[ -s "$TMP/client-ca.crt" ]] || die "Existing client Secret lacks its CA; cannot safely recover TLS."
      openssl x509 -in "$TMP/client-ca.crt" -outform DER > "$TMP/client-ca.der"
      openssl x509 -in "$TMP/ca.crt" -outform DER > "$TMP/ca.der"
      cmp -s "$TMP/client-ca.der" "$TMP/ca.der" || die "Client and signing CA differ; refusing to invalidate existing client certs."
      info "REUSE existing client identity and credentials"
    fi
    REUSE_CA=1
  elif [[ -n "$CLIENT_TLS_SECRET" || "$CURRENT_LISTENERS" == *EXTERNAL* ]]; then
    info "TLS RECOVERY BLOCKED: existing client identity or EXTERNAL listener, but signing CA unavailable"
    info "Inspect existing Secrets: oc get secrets -n $NS | grep kafka-poc"
    die "Restore original kafka-poc-external-tls or kafka-poc-ca-signing from backup; new server cert cannot be signed by the original CA."
  else
    info "Generate a new TLS CA (first install only)"
    openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days "$CERT_DAYS" \
      -subj '/CN=Kafka POC local CA' -addext 'basicConstraints=critical,CA:TRUE' \
      -addext 'keyUsage=critical,keyCertSign,cRLSign' \
      -keyout "$TMP/ca.key" -out "$TMP/ca.crt" >/dev/null 2>&1
  fi
  if [[ "$ROUTE_PREEXISTED" == 1 ]]; then
    info "REUSE existing Kafka passthrough Route $HOST"
  fi
  info "Issue server TLS certificate for existing Route using preserved CA"
  openssl req -new -newkey rsa:3072 -sha256 -nodes -subj '/CN=kafka-poc-server' \
    -keyout "$TMP/server.key" -out "$TMP/server.csr" >/dev/null 2>&1
  printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' "$HOST" > "$TMP/server.ext"
  openssl x509 -req -sha256 -days "$CERT_DAYS" -in "$TMP/server.csr" \
    -CA "$TMP/ca.crt" -CAkey "$TMP/ca.key" -CAcreateserial \
    -extfile "$TMP/server.ext" -out "$TMP/server.crt" >/dev/null 2>&1
  # Only create a client when it does not already exist. Existing client certs
  # must never be replaced by a broker-recovery operation.
  if [[ -z "$CLIENT_TLS_SECRET" ]]; then
    openssl req -new -newkey rsa:3072 -sha256 -nodes -subj '/CN=kafka-poc-client' \
      -keyout "$TMP/client.key" -out "$TMP/client.csr" >/dev/null 2>&1
    printf 'extendedKeyUsage=clientAuth\nbasicConstraints=CA:FALSE\n' > "$TMP/client.ext"
    openssl x509 -req -sha256 -days "$CERT_DAYS" -in "$TMP/client.csr" \
      -CA "$TMP/ca.crt" -CAkey "$TMP/ca.key" -CAserial "$TMP/ca.srl" \
      -extfile "$TMP/client.ext" -out "$TMP/client.crt" >/dev/null 2>&1
    openssl verify -CAfile "$TMP/ca.crt" -purpose sslclient "$TMP/client.crt" >/dev/null
  fi
  openssl verify -CAfile "$TMP/ca.crt" -purpose sslserver -verify_hostname "$HOST" "$TMP/server.crt" >/dev/null
  SPASS="$(openssl rand -hex 20)"
  export SPASS
  openssl pkcs12 -export -name kafka-poc-server -inkey "$TMP/server.key" \
    -in "$TMP/server.crt" -certfile "$TMP/ca.crt" -out "$TMP/server.p12" \
    -passout env:SPASS >/dev/null 2>&1
  if [[ -z "$CLIENT_TLS_SECRET" ]]; then
    CPASS="$(openssl rand -hex 20)"
    export CPASS
    openssl pkcs12 -export -name kafka-poc-client -inkey "$TMP/client.key" \
      -in "$TMP/client.crt" -certfile "$TMP/ca.crt" -out "$TMP/client.p12" \
      -passout env:CPASS >/dev/null 2>&1
  fi
  oc create secret generic kafka-poc-external-tls -n "$NS" \
    --from-file=server.p12="$TMP/server.p12" --from-file=ca.crt="$TMP/ca.crt" \
    --from-literal="keystore-password=$SPASS" >/dev/null
  if [[ -z "$CLIENT_TLS_SECRET" ]]; then
    printf 'security.protocol=SSL\nssl.truststore.type=PEM\nssl.truststore.location=/etc/kafka/client/ca.crt\nssl.keystore.type=PKCS12\nssl.keystore.location=/etc/kafka/client/client.p12\nssl.keystore.password=%s\n' "$CPASS" > "$TMP/client.properties"
    if command -v keytool >/dev/null 2>&1; then
      keytool -importkeystore -noprompt -srckeystore "$TMP/client.p12" \
        -srcstoretype PKCS12 -srcstorepass:env CPASS -destkeystore "$TMP/client-keystore.jks" \
        -deststoretype JKS -deststorepass:env CPASS -destkeypass:env CPASS >/dev/null 2>&1
      keytool -importcert -noprompt -alias kafka-ca -file "$TMP/ca.crt" \
        -keystore "$TMP/truststore.jks" -storetype JKS -storepass:env CPASS >/dev/null 2>&1
      printf 'security.protocol=SSL\nssl.truststore.type=JKS\nssl.truststore.location=/etc/kafka/client/truststore.jks\nssl.truststore.password=%s\nssl.keystore.type=JKS\nssl.keystore.location=/etc/kafka/client/client-keystore.jks\nssl.keystore.password=%s\nssl.key.password=%s\n' \
        "$CPASS" "$CPASS" "$CPASS" > "$TMP/client-jks.properties"
      oc create secret generic kafka-poc-client-tls -n "$NS" \
        --from-file=client.p12="$TMP/client.p12" --from-file=ca.crt="$TMP/ca.crt" \
        --from-file=client.properties="$TMP/client.properties" \
        --from-file=client-keystore.jks="$TMP/client-keystore.jks" \
        --from-file=truststore.jks="$TMP/truststore.jks" \
        --from-file=client-jks.properties="$TMP/client-jks.properties" >/dev/null
    else
      oc create secret generic kafka-poc-client-tls -n "$NS" \
        --from-file=client.p12="$TMP/client.p12" --from-file=ca.crt="$TMP/ca.crt" \
        --from-file=client.properties="$TMP/client.properties" >/dev/null
    fi
  fi
  # The CA signing key is very sensitive: lock down RBAC for this Secret.
  if [[ "$REUSE_CA" == 0 ]]; then
    oc create secret generic kafka-poc-ca-signing -n "$NS" \
      --from-file=ca.key="$TMP/ca.key" --from-file=ca.crt="$TMP/ca.crt" >/dev/null
  fi
  unset SPASS
  unset CPASS 2>/dev/null || true
else
  info "REUSE Kafka server TLS Secret; NO new certificates"
fi

# Check existing certificate matches Route hostname and has not expired.
oc get secret kafka-poc-external-tls -n "$NS" -o 'jsonpath={.data.server\.p12}' | base64 -d > "$TMP/active-server.p12"
STORE_PASS="$(oc get secret kafka-poc-external-tls -n "$NS" -o 'jsonpath={.data.keystore-password}' | base64 -d)"
[[ -s "$TMP/active-server.p12" && -n "$STORE_PASS" ]] || die "Invalid Kafka TLS Secret"
export STORE_PASS
openssl pkcs12 -in "$TMP/active-server.p12" -passin env:STORE_PASS -clcerts -nokeys > "$TMP/active-server.crt"
unset STORE_PASS
openssl x509 -in "$TMP/active-server.crt" -noout -checkhost "$HOST" | grep -q 'does match' || die "TLS SAN does not match Route hostname"
openssl x509 -in "$TMP/active-server.crt" -noout -checkend 0 >/dev/null || die "TLS certificate expired; explicit rotation required"
if ! exists secret/kafka-poc-client-tls; then
  info "WARNING: client Secret missing. Restore original client keys (not derivable from server Secret)."
fi
LISTENERS="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}')"
ADVERTISED="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_ADVERTISED_LISTENERS")].value}')"
if [[ "$LISTENERS" == *EXTERNAL* && "$ADVERTISED" == *"$HOST:443"* ]]; then
  info "REUSE existing external Kafka listener; no restart"
elif [[ "$LISTENERS" == *EXTERNAL* ]]; then
  die "External listener exists with different advertised hostname; manual review required"
else
  IMAGE="$(image_for cp-kafka 8.4.0-1-ubi9 sts/kafka-poc)"
  FILE="$(render ktls)"
  python3 - "$FILE" "$IMAGE" <<'PY'
import re,pathlib,sys
p=pathlib.Path(sys.argv[1])
s=p.read_text()
s,n=re.subn(r'(?m)^([ \t]*image: )\S+([ \t]*)$',lambda m:m.group(1)+sys.argv[2]+m.group(2),s)
if n!=1: raise SystemExit("Invalid Kafka image field")
p.write_text(s)
PY
  oc apply -n "$NS" -f "$FILE" >/dev/null
  info "Activated Kafka EXTERNAL TLS listener :9094"
fi
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
info "SUCCESS: Kafka + Schema Registry + Connect + REST Proxy + Kafbat + 2 Routes"
oc get sts,deploy,pods,svc,route,pvc -n "$NS"
printf '\nKafbat HTTPS: https://%s\n' "$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.host}')"
printf 'Kafka native TLS/mTLS: %s:443\n' "$HOST"
echo "Certificates persist in OpenShift Secrets; no local generated/ files."
