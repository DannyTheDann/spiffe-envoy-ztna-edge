#!/usr/bin/env bash
set -euo pipefail

# Drill 02: Verify Envoy RBAC allows GET /api/v1/health (200) from attested edge-a
# and blocks POST /admin (403) before reaching backend.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps spire-server spire-agent envoy curl python3 sha256sum

start_spire_stack "1h"
register_envoy_workload "spiffe://ztna.lab/workload/vps1-hub"
register_envoy_workload "spiffe://ztna.lab/workload/vps2-edge-a"

start_backend_http 18090
write_envoy_server_conf "${WORK_DIR}/envoy-server.yaml" 9901 18443 18090
write_envoy_client_conf "${WORK_DIR}/envoy-client.yaml" 9902 18080 18443 "spiffe://ztna.lab/workload/vps2-edge-a"

start_envoy_instance "server" "${WORK_DIR}/envoy-server.yaml" 9901 1
start_envoy_instance "client" "${WORK_DIR}/envoy-client.yaml" 9902 2

code_ok="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18080/api/v1/health")"
if [[ $code_ok != "200" ]]; then
  echo "FAIL: expected 200 for GET /api/v1/health, got $code_ok" >&2
  exit 1
fi
echo "PASS: GET /api/v1/health returned 200"

code_deny="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:18080/admin")"
if [[ $code_deny != "403" ]]; then
  echo "FAIL: expected 403 for POST /admin, got $code_deny" >&2
  exit 1
fi

if grep -q "POST /admin" "$BACKEND_LOG"; then
  echo "FAIL: POST /admin reached upstream backend despite Envoy RBAC" >&2
  exit 1
fi

echo "PASS: POST /admin rejected with 403 by Envoy RBAC"
print_diagnostic_views 9901
