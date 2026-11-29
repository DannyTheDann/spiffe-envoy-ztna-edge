#!/usr/bin/env bash
set -euo pipefail

# Drill 04: Attest a standalone ELF binary by unix:sha256, duplicate and append 1 null byte,
# and verify spire-agent blocks SVID issuance on unix:sha256 mismatch.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=drills/lib.sh
source "${SCRIPT_DIR}/lib.sh"

register_cleanup
require_drill_deps spire-server spire-agent sha256sum python3

start_spire_stack "1h"

CLIENT_BIN="${WORK_DIR}/attest-client"
TAMPERED_BIN="${WORK_DIR}/attest-client-tampered"
cp /usr/local/bin/spire-agent "$CLIENT_BIN"
chmod 0755 "$CLIENT_BIN"

UID_NUM="$(id -u)"
ORIG_SHA="$(sha256sum "$CLIENT_BIN" | awk '{print $1}')"
spire-server entry create -socketPath "$SERVER_SOCK" \
  -spiffeID "spiffe://ztna.lab/workload/integrity-test" \
  -parentID "spiffe://ztna.lab/node/drill" \
  -selector "unix:uid:${UID_NUM}" \
  -selector "unix:sha256:${ORIG_SHA}" >/dev/null

fetched=0
for _ in $(seq 1 20); do
  if "$CLIENT_BIN" api fetch x509 -socketPath "$AGENT_SOCK" -silent >/dev/null 2>&1; then
    fetched=1
    break
  fi
  sleep 1
done

if [[ $fetched -ne 1 ]]; then
  echo "FAIL: attested ELF binary failed to fetch X.509-SVID" >&2
  cat "$AGENT_LOG" >&2 || true
  exit 1
fi
echo "PASS: intact ELF binary (${ORIG_SHA}) obtained X.509-SVID"

cp "$CLIENT_BIN" "$TAMPERED_BIN"
printf '\x00' >>"$TAMPERED_BIN"
chmod 0755 "$TAMPERED_BIN"
NEW_SHA="$(sha256sum "$TAMPERED_BIN" | awk '{print $1}')"

if timeout 8 "$TAMPERED_BIN" api fetch x509 -socketPath "$AGENT_SOCK" -timeout 5s >/dev/null 2>&1; then
  echo "FAIL: tampered ELF binary (${NEW_SHA}) unexpectedly received an SVID" >&2
  exit 1
fi

sleep 0.5
if ! grep -qE "No identity issued|${NEW_SHA}" "$AGENT_LOG"; then
  echo "FAIL: spire-agent log did not record blocked SVID issuance for tampered ELF (${NEW_SHA})" >&2
  cat "$AGENT_LOG" >&2
  exit 1
fi

echo "PASS: 1-byte ELF append changed sha256 to ${NEW_SHA} and blocked SVID issuance"
echo "--- [View 1: Identity Plane] ---"
spire-server entry show -socketPath "$SERVER_SOCK" || true
echo "--- [View 3: spire-agent Attestation Log] ---"
grep -E "sha256|No identity issued|PID attested" "$AGENT_LOG" | tail -n 20 || true
