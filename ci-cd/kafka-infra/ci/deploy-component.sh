#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  init) exec bash install-2026-11-26/init.sh ;;
  kafka)
    source_file=install-2026-11-26/install.sh
    # Fail closed if the reviewed installer changes.
    [[ "$(git hash-object "$source_file")" == fc8eeb8a5dc69aab532b55ad7849cb440dba4475 ]] || { echo 'Installer changed: review Kafka boundary'; exit 1; }
    marker='SRCFG_HASH="$(apply_config srcfg)"'
    [[ $(grep -Fxc "$marker" "$source_file") == 1 ]] || { echo 'Invalid Kafka boundary'; exit 1; }
    tmp=$(mktemp install-2026-11-26/.ci-kafka.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    awk -v marker="$marker" '$0 == marker {exit} {print}' "$source_file" > "$tmp"
    bash "$tmp"
    ;;
  schema-registry|kafka-connect|kafka-rest|kafbat)
    source_file=install-2026-11-26/install.sh
    [[ "$(git hash-object "$source_file")" == fc8eeb8a5dc69aab532b55ad7849cb440dba4475 ]] || { echo 'Installer changed: review component boundaries'; exit 1; }
    # Reuse the original functions and only the selected component block.
    # Keep the temporary script alongside install.sh so ROOT resolves correctly.
    tmp=$(mktemp install-2026-11-26/.ci-component.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    case "$1" in
      schema-registry)
        first='SRCFG_HASH="$(apply_config srcfg)"'
        last='ensure pvc/kafka-connect-plugins kcpvc'
        ;;
      kafka-connect)
        first='ensure pvc/kafka-connect-plugins kcpvc'
        last='RPCFG_HASH="$(apply_config rpcfg)"'
        ;;
      kafka-rest)
        first='RPCFG_HASH="$(apply_config rpcfg)"'
        last='UICFG_HASH="$(apply_config uicfg)"'
        oc rollout status deployment/schema-registry -n "$OPENSHIFT_NAMESPACE" --timeout=300s
        ;;
      kafbat)
        first='UICFG_HASH="$(apply_config uicfg)"'
        last='info "INSTALL_OK:'
        oc rollout status deployment/schema-registry -n "$OPENSHIFT_NAMESPACE" --timeout=300s
        oc rollout status deployment/kafka-connect -n "$OPENSHIFT_NAMESPACE" --timeout=300s
        oc get secret kafbat-ui-auth -n "$OPENSHIFT_NAMESPACE" -o name >/dev/null
        oc get route kafka-ui -n "$OPENSHIFT_NAMESPACE" -o name >/dev/null
        ;;
    esac
    oc rollout status sts/kafka-poc -n "$OPENSHIFT_NAMESPACE" --timeout=300s
    awk -v first="$first" -v last="$last" '
      BEGIN { common=1; selected=0; found=0; ended=0 }
      index($0,"info \"Install Kafka workloads")==1 { common=0 }
      $0==first { selected=1; found++ }
      selected && index($0,last)==1 { selected=0; ended++ }
      common || selected { print }
      END { if (found!=1 || ended!=1) exit 1 }
    ' "$source_file" > "$tmp"
    bash -n "$tmp"
    bash "$tmp"
    ;;
  *) echo 'Unknown component' >&2; exit 1 ;;
esac
