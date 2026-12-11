#!/usr/bin/env bash
set -euo pipefail
grep -Fxq '  AUTH_TYPE: "LOGIN_FORM"' kafka-ui/configmap.yaml || { echo "Kafbat login must remain enabled" >&2; exit 1; }
oc get secret kafbat-ui-auth -o name >/dev/null
