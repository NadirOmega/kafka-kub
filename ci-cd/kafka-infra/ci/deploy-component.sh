#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  init) exec bash install-2026-11-26/init.sh ;;
  kafka|schema-registry|kafka-connect|kafka-rest|kafbat) exec bash install-2026-11-26/install.sh "$1" ;;
  *) echo "Unknown component" >&2; exit 2 ;;
esac
