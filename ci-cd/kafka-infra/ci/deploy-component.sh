#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  init) exec bash install-2026-11-26/init.sh ;;
  kafka)
    source_file=install-2026-11-26/install.sh
    # Fail closed if the reviewed installer changes.
    [[ "$(git hash-object "$source_file")" == f8f3a24e7ebfdb299dac3e2e535c7e373caedc95 ]] || { echo 'Installer changed: review Kafka boundary'; exit 1; }
    marker='SRCFG_HASH="$(apply_config srcfg)"'
    [[ $(grep -Fxc "$marker" "$source_file") == 1 ]] || { echo 'Invalid Kafka boundary'; exit 1; }
    tmp=$(mktemp install-2026-11-26/.ci-kafka.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    awk -v marker="$marker" '$0 == marker {exit} {print}' "$source_file" > "$tmp"
    bash "$tmp"
    ;;
  *) echo 'Unknown component' >&2; exit 1 ;;
esac
