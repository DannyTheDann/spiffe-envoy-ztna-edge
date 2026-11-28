#!/usr/bin/env bash
set -euo pipefail

# Install Envoy v1.40.2 static x86_64 release binary verified against checksums.txt.asc.

ENVOY_VERSION="v1.40.2"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE=""
BINARIES_ONLY=0

usage() {
  cat <<'EOF' >&2
Usage: install-envoy.sh [--node <vps1-hub|vps2-edge-a|vps3-edge-b>] [--binaries-only]
EOF
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --node)
    [[ $# -ge 2 ]] || usage
    NODE="$2"
    shift 2
    ;;
  --binaries-only)
    BINARIES_ONLY=1
    shift
    ;;
  *)
    usage
    ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  echo "install-envoy.sh must run as root" >&2
  exit 1
fi

TMPDIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMPDIR"
}
trap cleanup EXIT

BIN_NAME="envoy-1.40.2-linux-x86_64"
BASE_URL="https://github.com/envoyproxy/envoy/releases/download/${ENVOY_VERSION}"

curl -fsSL "${BASE_URL}/${BIN_NAME}" -o "${TMPDIR}/${BIN_NAME}"
curl -fsSL "${BASE_URL}/checksums.txt.asc" -o "${TMPDIR}/checksums.txt.asc"

(
  cd "$TMPDIR"
  grep "${BIN_NAME}$" checksums.txt.asc | awk -v bin="$BIN_NAME" '{print $1"  "bin}' | sha256sum -c -
)

install -m 0755 -o root -g root "${TMPDIR}/${BIN_NAME}" /usr/local/bin/envoy

if [[ $BINARIES_ONLY -eq 1 ]]; then
  exit 0
fi

[[ -n $NODE ]] || {
  echo "--node required when installing Envoy service configuration" >&2
  exit 2
}

if ! id -u envoy >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin envoy
fi

install -d -m 0750 -o envoy -g envoy /etc/envoy /var/log/envoy
install -m 0640 -o root -g envoy "${REPO_ROOT}/configs/envoy/${NODE}.yaml" /etc/envoy/envoy.yaml
/usr/local/bin/envoy --mode validate -c /etc/envoy/envoy.yaml
install -m 0644 "${REPO_ROOT}/systemd/envoy.service" /etc/systemd/system/envoy.service
systemctl daemon-reload
