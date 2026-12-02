#!/usr/bin/env bash
# Upload a complete plugin's JARs without tar inside the container.
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 PLUGIN_NAME LOCAL_LIB_DIR" >&2; exit 1; }
PLUGIN="$1"
SRC="$2"
[[ "$PLUGIN" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || { echo "Invalid plugin name" >&2; exit 1; }
[[ -d "$SRC" ]] || { echo "Missing local lib directory" >&2; exit 1; }
shopt -s nullglob
JARS=("$SRC"/*.jar)
(( ${#JARS[@]} > 0 )) || { echo "No JARs found" >&2; exit 1; }
for FILE in "${JARS[@]}"; do
  [[ "$(basename "$FILE")" =~ ^[a-zA-Z0-9][a-zA-Z0-9._+-]*\.jar$ ]] || { echo "Invalid JAR filename: $FILE" >&2; exit 1; }
done
NS="$(oc project -q)"
DEST="/opt/kafka/plugins/$PLUGIN"
oc rollout status deployment/kafka-connect -n "$NS" --timeout=300s
oc exec -n "$NS" deploy/kafka-connect -- sh -c 'test -w /opt/kafka/plugins && mkdir "$1"' sh "$DEST"
for FILE in "${JARS[@]}"; do
  NAME="$(basename "$FILE")"
  echo "Uploading $NAME"
  oc exec -i -n "$NS" deploy/kafka-connect -- sh -c 'cat > "$1"' sh "$DEST/$NAME" < "$FILE"
  LOCAL_SIZE="$(wc -c < "$FILE" | tr -d '[:space:]')"
  REMOTE_SIZE="$(oc exec -n "$NS" deploy/kafka-connect -- sh -c 'wc -c < "$1"' sh "$DEST/$NAME" | tr -d '[:space:]')"
  [[ "$LOCAL_SIZE" == "$REMOTE_SIZE" ]] || { echo "Size mismatch: $NAME" >&2; exit 1; }
done
oc exec -n "$NS" deploy/kafka-connect -- ls -lh "$DEST"
echo "Upload complete. Restart Kafka Connect explicitly to discover plugins."
