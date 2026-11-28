#!/usr/bin/env bash
set -euo pipefail

# Register SPIRE agent join tokens and Envoy workload entries on vps3-edge-b.

SERVER_SOCK="/run/spire/server/api.sock"
ENVOY_BIN="/usr/local/bin/envoy"

if [[ $EUID -ne 0 ]]; then
  echo "enroll-nodes.sh must run as root on vps3-edge-b" >&2
  exit 1
fi

if [[ ! -x $ENVOY_BIN ]]; then
  echo "Missing Envoy binary at $ENVOY_BIN" >&2
  exit 1
fi

ENVOY_UID="$(id -u envoy)"
ENVOY_SHA256="$(sha256sum "$ENVOY_BIN" | awk '{print $1}')"

for node in vps1-hub vps2-edge-a vps3-edge-b; do
  echo "Join token for ${node}:"
  spire-server token generate -socketPath "$SERVER_SOCK" \
    -spiffeID "spiffe://ztna.lab/spire/agent/${node}"

  spire-server entry create -socketPath "$SERVER_SOCK" \
    -spiffeID "spiffe://ztna.lab/workload/${node}" \
    -parentID "spiffe://ztna.lab/spire/agent/${node}" \
    -selector "unix:uid:${ENVOY_UID}" \
    -selector "unix:sha256:${ENVOY_SHA256}" || true
done

spire-server entry show -socketPath "$SERVER_SOCK"
