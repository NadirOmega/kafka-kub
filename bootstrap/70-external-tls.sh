#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
for cmd in openssl base64; do need "$cmd"; done
require_exists sts/kafka-poc
TLS_DIR="$ROOT/kafka-external/generated"
TLS_SECRET="kafka-poc-external-tls"

# Preserve already assigned Route hostname. Never replace an existing Route.
if exists svc/kafka-poc-external; then
  info "REUSE Service kafka-poc-external"
else
  apply_manifest "$ROOT/kafka-external/01-service.yaml"
fi
if exists route/kafka-poc-external; then
  info "REUSE Route kafka-poc-external"
else
  apply_manifest "$ROOT/kafka-external/02-route.yaml"
fi

route_mode="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.tls.termination}')"
[[ "$route_mode" == passthrough ]] || die "Existing route must be TLS passthrough, not $route_mode"
HOST="$(oc get route kafka-poc-external -n "$NS" -o jsonpath='{.spec.host}')"
[[ -n "$HOST" && "$HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Invalid Route host"

if exists "secret/$TLS_SECRET"; then
  info "REUSE existing broker TLS Secret — no certificate regeneration"
elif [[ -s "$TLS_DIR/tls-secret.yaml" && -s "$TLS_DIR/server.crt" ]]; then
  info "RESTORE existing local TLS Secret (do not create new CA)"
  apply_manifest "$TLS_DIR/tls-secret.yaml"
else
  [[ ! -e "$TLS_DIR/ca.key" ]] || die "Partial TLS generation. Restore files instead of replacing CA."
  info "Generate a NEW POC TLS identity one time only"
  bash "$ROOT/kafka-external/prepare.sh"
  apply_manifest "$TLS_DIR/tls-secret.yaml"
fi

# Persist client credentials as a reusable Secret, independent of the local checkout.
# Historical installations without local client keys cannot reconstruct a client identity
# from the server Secret; they must restore their existing client material explicitly.
if exists secret/kafka-poc-client-tls; then
  info "REUSE persistent Kafka client TLS Secret"
elif [[ -s "$TLS_DIR/client.p12" && -s "$TLS_DIR/ca.crt" && -s "$TLS_DIR/client.properties" ]]; then
  info "Persist initial client TLS credentials in OpenShift Secret"
  mkdir -p "$OUT"
  sed "s|$TLS_DIR/|/etc/kafka/client/|g" "$TLS_DIR/client.properties" > "$OUT/client-secret.properties"
  oc create secret generic kafka-poc-client-tls -n "$NS" \
    --from-file=client.p12="$TLS_DIR/client.p12" \
    --from-file=ca.crt="$TLS_DIR/ca.crt" \
    --from-file=client.properties="$OUT/client-secret.properties" \
    --dry-run=client -o yaml | oc apply -n "$NS" -f - >/dev/null
else
  warn "No persistent Kafka client TLS Secret or local client material: broker will start, but mTLS client test requires recovering credentials"
fi

# Read the existing certificate from the Kubernetes Secret. No local private keys
# required to redeploy the broker after cleaning workloads.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
oc get secret "$TLS_SECRET" -n "$NS" -o jsonpath='{.data.server\.p12}' | base64 -d > "$tmp/server.p12"
KAFKA_STORE_PASS="$(oc get secret "$TLS_SECRET" -n "$NS" -o jsonpath='{.data.keystore-password}' | base64 -d)"
[[ -s "$tmp/server.p12" && -n "$KAFKA_STORE_PASS" ]] || die "TLS Secret incomplete"
export KAFKA_STORE_PASS
openssl pkcs12 -in "$tmp/server.p12" -passin env:KAFKA_STORE_PASS -clcerts -nokeys > "$tmp/server.crt"
unset KAFKA_STORE_PASS
openssl x509 -in "$tmp/server.crt" -noout -checkhost "$HOST" | grep -q 'does match' || die "Existing TLS cert SAN does not match Route; explicit rotation required"
openssl x509 -in "$tmp/server.crt" -noout -checkend 0 >/dev/null || die "TLS cert expired; explicit rotation required"

# A complete Kafka StatefulSet is always rendered from Git (never patched).
ref="$(oc get pod kafka-poc-0 -n "$NS" -o jsonpath='{.spec.containers[0].image}')"
[[ "$ref" == *cp-kafka@sha256:* ]] || ref="$(image_ref cp-kafka "$CP_TAG")"
mkdir -p "$OUT"
sed "s/EXTERNAL_HOST_PLACEHOLDER/$HOST/g" "$ROOT/kafka-external/statefulset.template.yaml" > "$OUT/kafka-external-base.yaml"
render_image "$OUT/kafka-external-base.yaml" "$OUT/kafka-external.yaml" "$ref"

listeners="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}')"
advertised="$(oc get sts kafka-poc -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_ADVERTISED_LISTENERS")].value}')"
if [[ "$listeners" == *EXTERNAL* && "$advertised" == *"$HOST:443"* && "${RECONCILE:-0}" != 1 ]]; then
  info "REUSE active TLS StatefulSet (RECONCILE=1 to re-apply template)"
else
  info "APPLY full TLS StatefulSet: no PVC or Cluster ID deletion"
  apply_manifest "$OUT/kafka-external.yaml"
fi
oc rollout status sts/kafka-poc -n "$NS" --timeout=300s
info "EXTERNAL_TLS_READY: Kafka native protocol over TLS passthrough :443, SNI=$HOST"
