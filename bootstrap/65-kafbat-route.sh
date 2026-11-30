#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
check_context
require_exists deployment/kafka-ui
require_exists secret/kafbat-ui-auth
auth="$(oc get deployment kafka-ui -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="AUTH_TYPE")].value}')"
[[ "$auth" == LOGIN_FORM ]] || die "Kafbat login is not enabled. Refusing public Route."
wait_deployment kafka-ui
if exists route/kafka-ui; then
  info "REUSE existing UI Route hostname"
else
  apply_manifest "$ROOT/kafka-ui/public/01-route.yaml"
fi
termination="$(oc get route kafka-ui -n "$NS" -o jsonpath='{.spec.tls.termination}')"
[[ "$termination" == edge ]] || die "Kafbat Route unexpectedly not TLS Edge"
oc get route kafka-ui -n "$NS" -o jsonpath='https://{.spec.host}{"\n"}'
info "KAFBAT_ROUTE_READY (verify browser login and external reachability)"
