#!/usr/bin/env bash
# Legacy name retained as a compatibility alias.
# install.sh handles internal components, Routes and TLS persistence itself.
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install.sh" "$@"
