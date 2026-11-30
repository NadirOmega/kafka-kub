#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Complete install/reinstall; skips existing resources by default.
# Preserve Route hosts, KRaft Cluster ID, PVC, passwords and broker TLS Secret.
for name in 00-preflight 10-images 20-kafka 30-schema-registry 40-connect 50-rest-proxy 60-kafbat 65-kafbat-route 70-external-tls; do
  printf '\n===== %s =====\n' "$name"
  bash "$ROOT/$name.sh"
done
printf '\nINSTALL_ALL_OK (including UI Route + Kafka native TLS Route)\n'
printf 'Run: bash bootstrap/90-tests.sh\n'
printf 'Run external mTLS smoke if client files exist: TEST_EXTERNAL=1 bash bootstrap/90-tests.sh\n'
