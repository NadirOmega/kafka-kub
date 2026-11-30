#!/usr/bin/env bash
# One-time migration of EXISTING local Kafka client certs to a persistent OpenShift Secret.
# Usage: CERT_DIR=/path/to/generated/namespace/timestamp bash install-2026-11-26/persist-client-tls.sh
set -euo pipefail
umask 077
NS="$(oc project -q)"
[[ -n "$NS" ]] || { echo "No namespace selected" >&2; exit 1; }
SECRET=kafka-poc-client-tls

if oc get secret "$SECRET" -n "$NS" >/dev/null 2>&1; then
  echo "REUSE: $SECRET already exists in namespace $NS; no changes made."
  exit 0
fi
DIR="${CERT_DIR:-}"
[[ -n "$DIR" && -d "$DIR" ]] || {
  echo "Specify CERT_DIR containing the original client.p12, ca.crt and client.properties." >&2
  exit 1
}
for name in client.p12 ca.crt client.properties; do
  [[ -s "$DIR/$name" ]] || { echo "Missing file: $DIR/$name" >&2; exit 1; }
done
mkdir -p "$(dirname "$DIR")" 2>/dev/null || true
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
sed "s|$DIR/|/etc/kafka/client/|g" "$DIR/client.properties" > "$TMP/client.properties"
# If properties were produced with an alternate absolute path, normalize only cert paths.
sed -i -e 's|^ssl.keystore.location=.*|ssl.keystore.location=/etc/kafka/client/client.p12|' \
  -e 's|^ssl.truststore.location=.*|ssl.truststore.location=/etc/kafka/client/ca.crt|' "$TMP/client.properties"

args=(--from-file=client.p12="$DIR/client.p12"
      --from-file=ca.crt="$DIR/ca.crt"
      --from-file=client.properties="$TMP/client.properties")
if [[ -s "$DIR/client-keystore.jks" && -s "$DIR/truststore.jks" && -s "$DIR/client-jks.properties" ]]; then
  sed "s|$DIR/|/etc/kafka/client/|g" "$DIR/client-jks.properties" > "$TMP/client-jks.properties"
  args+=(--from-file=client-keystore.jks="$DIR/client-keystore.jks"
         --from-file=truststore.jks="$DIR/truststore.jks"
         --from-file=client-jks.properties="$TMP/client-jks.properties")
fi
if [[ -s "$DIR/passwords.txt" ]]; then
  args+=(--from-file=passwords.txt="$DIR/passwords.txt")
fi
oc create secret generic "$SECRET" -n "$NS" "${args[@]}" >/dev/null
echo "CREATED persistent client Secret $SECRET in $NS (do not commit local private files)."
echo "Test from any checkout: NS=$NS bash kafka-external/smoke-test.sh"
