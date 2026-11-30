#!/usr/bin/env bash
# Compatibility alias: the full implementation is entirely in install.sh.
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install.sh" "$@"
