#!/usr/bin/env bash
set -euo pipefail

# Drill 01: Run SPIRE server with 120s SVID TTL, poll Envoy /certs across rotation
# while sending continuous mTLS requests, and confirm zero errors and zero disk keys.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps spire-server spire-agent envoy curl python3 sha256sum

start_spire_stack "120s"
register_envoy_workload "spiffe://ztna.lab/workload/vps1-hub"
register_envoy_workload "spiffe://ztna.lab/workload/vps2-edge-a"

start_backend_http 18090
write_envoy_server_conf "${WORK_DIR}/envoy-server.yaml" 9901 18443 18090
write_envoy_client_conf "${WORK_DIR}/envoy-client.yaml" 9902 18080 18443 "spiffe://ztna.lab/workload/vps2-edge-a"

start_envoy_instance "server" "${WORK_DIR}/envoy-server.yaml" 9901 1
start_envoy_instance "client" "${WORK_DIR}/envoy-client.yaml" 9902 2

get_hub_cert_expiry() {
  curl -fsS "http://127.0.0.1:9901/certs" | python3 -c '
import json, sys
data = json.load(sys.stdin)
for c in data.get("certificates", []):
    for chain in c.get("cert_chain", []):
        san = json.dumps(chain.get("subject_alt_names", []))
        if "vps1-hub" in san:
            print(
                chain.get("serial_number", ""),
                chain.get("valid_from", ""),
                chain.get("expiration_time", ""),
            )
            sys.exit(0)
'
}

initial_cert=""
for _ in $(seq 1 20); do
  initial_cert="$(get_hub_cert_expiry || true)"
  if [[ -n $initial_cert ]]; then
    break
  fi
  sleep 0.5
done
[[ -n $initial_cert ]] || {
  echo "FAIL: initial SDS cert not loaded in Envoy /certs" >&2
  exit 1
}
echo "Initial SVID cert: $initial_cert"

# Warm up initial mTLS handshake before continuous request loop.
curl -fsS "http://127.0.0.1:18080/api/v1/health" >/dev/null

rotated=0
reqs=0
for _ in $(seq 1 50); do
  if ! curl -fsS "http://127.0.0.1:18080/api/v1/health" >/dev/null; then
    echo "FAIL: mTLS request failed during SVID rotation loop" >&2
    exit 1
  fi
  reqs=$((reqs + 1))

  current_cert="$(get_hub_cert_expiry || true)"
  if [[ -n $current_cert && $current_cert != "$initial_cert" ]]; then
    echo "Rotated SVID cert: $current_cert (after ${reqs} requests)"
    rotated=1
    break
  fi
  sleep 2
done

if [[ $rotated -ne 1 ]]; then
  echo "FAIL: X.509-SVID did not rotate within 100s under 120s TTL" >&2
  exit 1
fi

disk_keys="$(find "${WORK_DIR}/agent-data" -type f \( -name '*.key' -o -name '*.pem' \))"
if [[ -n $disk_keys ]]; then
  echo "FAIL: unexpected private key material written to agent disk: $disk_keys" >&2
  exit 1
fi

echo "PASS: SVID rotated without errors across ${reqs} mTLS requests and zero agent keys on disk"
print_diagnostic_views 9901
