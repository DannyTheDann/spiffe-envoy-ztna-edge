#!/usr/bin/env bash
set -euo pipefail

# Drill 03: Present a valid ztna.lab X.509-SVID for an unpinned SPIFFE ID;
# verify Envoy peer SAN pinning drops the TLS handshake before HTTP/backend.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps spire-server spire-agent envoy curl python3 sha256sum

start_spire_stack "1h"
register_envoy_workload "spiffe://ztna.lab/workload/vps1-hub"
register_envoy_workload "spiffe://ztna.lab/workload/rogue-edge"

start_backend_http 18090
write_envoy_server_conf "${WORK_DIR}/envoy-server.yaml" 9901 18443 18090
write_envoy_client_conf "${WORK_DIR}/envoy-client.yaml" 9903 18081 18443 "spiffe://ztna.lab/workload/rogue-edge"

start_envoy_instance "server" "${WORK_DIR}/envoy-server.yaml" 9901 1
start_envoy_instance "rogue" "${WORK_DIR}/envoy-client.yaml" 9903 3

# Clear probe log entry created by start_backend_http warmup.
: >"$BACKEND_LOG"

rogue_code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18081/api/v1/health" || true)"
if [[ $rogue_code == "200" ]]; then
  echo "FAIL: unpinned SPIFFE ID spiffe://ztna.lab/workload/rogue-edge succeeded" >&2
  exit 1
fi

if [[ -s $BACKEND_LOG ]]; then
  echo "FAIL: request from unpinned peer reached backend: $(cat "$BACKEND_LOG")" >&2
  exit 1
fi

stats_out="$(curl -s "http://127.0.0.1:9901/stats")"
if ! grep -qE 'listener\.127\.0\.0\.1_18443\.ssl\.(fail_verify_san|handshake_error|connection_error): [1-9]' <<<"$stats_out"; then
  echo "FAIL: expected TLS SAN verification failure counter on Envoy listener" >&2
  grep -E 'ssl\.' <<<"$stats_out" >&2 || true
  exit 1
fi

echo "PASS: valid ztna.lab cert for unpinned SPIFFE ID rejected at TLS handshake (HTTP code=${rogue_code})"
print_diagnostic_views 9901
