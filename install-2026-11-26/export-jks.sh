#!/usr/bin/env bash
# Standalone export of Kafka client JKS files from persistent OpenShift Secret.
# No repo-local certificates, no other scripts, no changes to OpenShift resources.
set -Eeuo pipefail
umask 077
for cmd in oc base64 keytool grep cut; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: missing $cmd" >&2; exit 1; }
done
NS="$(oc project -q)"
[[ -n "$NS" ]] || { echo "ERROR: select OpenShift namespace" >&2; exit 1; }
SECRET=kafka-poc-client-tls
oc get "secret/$SECRET" -n "$NS" >/dev/null || {
  echo "ERROR: client TLS Secret missing. Restore or migrate original client keys first." >&2; exit 1;
}
OUT="$(mktemp -d "$PWD/kafka-jks-$NS-XXXXXXXX")"
OK=0
cleanup() { if [[ "$OK" != 1 ]]; then rm -rf "$OUT"; fi; }
trap cleanup EXIT
chmod 700 "$OUT"
has_key() {
  [[ -n "$(oc get secret "$SECRET" -n "$NS" -o "go-template={{index .data \"$1\"}}" 2>/dev/null)" ]]
}
extract() {
  local key="$1" file="$2"
  has_key "$key" || { echo "ERROR: missing key $key" >&2; exit 1; }
  oc get secret "$SECRET" -n "$NS" -o "go-template={{index .data \"$key\"}}" | base64 -d > "$OUT/$file"
  [[ -s "$OUT/$file" ]] || { echo "ERROR: empty key $key" >&2; exit 1; }
  chmod 600 "$OUT/$file"
}
property() {
  local key="$1" file="$2"
  grep -m1 "^$key=" "$file" | cut -d= -f2-
}

extract ca.crt ca.crt
if has_key client-keystore.jks && has_key truststore.jks && has_key client-jks.properties; then
  echo "Exporting existing JKS from persistent Secret"
  extract client-keystore.jks client-keystore.jks
  extract truststore.jks truststore.jks
  extract client-jks.properties original-client-jks.properties
  KS_PASS="$(property ssl.keystore.password "$OUT/original-client-jks.properties")"
  KEY_PASS="$(property ssl.key.password "$OUT/original-client-jks.properties")"
  TS_PASS="$(property ssl.truststore.password "$OUT/original-client-jks.properties")"
  [[ -n "$KS_PASS" && -n "$TS_PASS" ]] || { echo "ERROR: JKS passwords missing" >&2; exit 1; }
  [[ -n "$KEY_PASS" ]] || KEY_PASS="$KS_PASS"
  rm -f "$OUT/original-client-jks.properties"
else
  echo "Converting existing client PKCS12 and CA to JKS"
  extract client.p12 client.p12
  extract client.properties original-client.properties
  KS_PASS="$(property ssl.keystore.password "$OUT/original-client.properties")"
  [[ -n "$KS_PASS" ]] || { echo "ERROR: client PKCS12 password missing" >&2; exit 1; }
  KEY_PASS="$KS_PASS"
  TS_PASS="$KS_PASS"
  export KS_PASS
  keytool -importkeystore -noprompt -srckeystore "$OUT/client.p12" \
    -srcstoretype PKCS12 -srcstorepass:env KS_PASS \
    -destkeystore "$OUT/client-keystore.jks" -deststoretype JKS \
    -deststorepass:env KS_PASS -destkeypass:env KS_PASS >/dev/null 2>&1
  keytool -importcert -noprompt -alias kafka-ca -file "$OUT/ca.crt" \
    -keystore "$OUT/truststore.jks" -storetype JKS \
    -storepass:env KS_PASS >/dev/null 2>&1
  rm -f "$OUT/client.p12" "$OUT/original-client.properties"
fi

export EXPORT_KS_PASS="$KS_PASS" EXPORT_TS_PASS="$TS_PASS"
keytool -list -keystore "$OUT/client-keystore.jks" -storetype JKS \
  -storepass:env EXPORT_KS_PASS >/dev/null 2>&1 || {
    echo "ERROR: invalid client-keystore.jks or password" >&2; exit 1;
  }
keytool -list -keystore "$OUT/truststore.jks" -storetype JKS \
  -storepass:env EXPORT_TS_PASS >/dev/null 2>&1 || {
    echo "ERROR: invalid truststore.jks or password" >&2; exit 1;
  }
unset EXPORT_KS_PASS EXPORT_TS_PASS
cat > "$OUT/client-jks.properties" <<EOF
security.protocol=SSL
ssl.keystore.type=JKS
ssl.keystore.location=$OUT/client-keystore.jks
ssl.keystore.password=$KS_PASS
ssl.key.password=$KEY_PASS
ssl.truststore.type=JKS
ssl.truststore.location=$OUT/truststore.jks
ssl.truststore.password=$TS_PASS
EOF
cat > "$OUT/passwords.txt" <<EOF
client_keystore_password=$KS_PASS
client_key_password=$KEY_PASS
truststore_password=$TS_PASS
EOF
chmod 600 "$OUT/client-jks.properties" "$OUT/passwords.txt" "$OUT/client-keystore.jks" "$OUT/truststore.jks"
unset KS_PASS KEY_PASS TS_PASS
echo "SUCCESS: JKS exported into $OUT"
echo "client-keystore.jks, truststore.jks, client-jks.properties, passwords.txt, ca.crt"
echo "Passwords were NOT printed. Treat the export directory as sensitive."
OK=1
