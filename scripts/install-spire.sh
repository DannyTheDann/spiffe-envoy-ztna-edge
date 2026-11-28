#!/usr/bin/env bash
set -euo pipefail

# Install SPIRE v1.16.0 musl binaries verified against upstream SHA-256.

SPIRE_VERSION="1.16.0"
PINNED_SHA256="7bcf5e167151a1fc58293768462b44e155ba8784214582aefa6adf18c633d1d5"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROLE="both"
NODE=""
BINARIES_ONLY=0

usage() {
  cat <<'EOF' >&2
Usage: install-spire.sh [--role <server|agent|both>] [--node <vps1-hub|vps2-edge-a|vps3-edge-b>] [--binaries-only]
EOF
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --role)
    [[ $# -ge 2 ]] || usage
    ROLE="$2"
    shift 2
    ;;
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

case "$ROLE" in
server | agent | both) ;;
*) usage ;;
esac

if [[ $EUID -ne 0 ]]; then
  echo "install-spire.sh must run as root" >&2
  exit 1
fi

TMPDIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMPDIR"
}
trap cleanup EXIT

TARBALL="spire-${SPIRE_VERSION}-linux-amd64-musl.tar.gz"
SUMFILE="spire-${SPIRE_VERSION}-linux-amd64-musl_sha256sum.txt"
BASE_URL="https://github.com/spiffe/spire/releases/download/v${SPIRE_VERSION}"

curl -fsSL "${BASE_URL}/${TARBALL}" -o "${TMPDIR}/${TARBALL}"
curl -fsSL "${BASE_URL}/${SUMFILE}" -o "${TMPDIR}/${SUMFILE}"

(
  cd "$TMPDIR"
  echo "${PINNED_SHA256}  ${TARBALL}" | sha256sum -c -
  grep -F "${TARBALL}" "$SUMFILE" | sha256sum -c -
)

tar -xzf "${TMPDIR}/${TARBALL}" -C "$TMPDIR"
UNPACKED="${TMPDIR}/spire-${SPIRE_VERSION}"

ensure_user() {
  local user="$1"
  if ! id -u "$user" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$user"
  fi
}

if [[ $ROLE == "server" || $ROLE == "both" ]]; then
  install -m 0755 -o root -g root "${UNPACKED}/bin/spire-server" /usr/local/bin/spire-server
fi
if [[ $ROLE == "agent" || $ROLE == "both" ]]; then
  install -m 0755 -o root -g root "${UNPACKED}/bin/spire-agent" /usr/local/bin/spire-agent
fi

if [[ $BINARIES_ONLY -eq 1 ]]; then
  exit 0
fi

if [[ $ROLE == "server" || $ROLE == "both" ]]; then
  ensure_user "spire-server"
  install -d -m 0750 -o spire-server -g spire-server /etc/spire/server /var/lib/spire/server /run/spire/server
  install -m 0640 -o root -g spire-server "${REPO_ROOT}/configs/spire/server.conf" /etc/spire/server/server.conf
  install -m 0644 "${REPO_ROOT}/systemd/spire-server.service" /etc/systemd/system/spire-server.service
fi

if [[ $ROLE == "agent" || $ROLE == "both" ]]; then
  [[ -n $NODE ]] || {
    echo "--node required when configuring spire-agent" >&2
    exit 2
  }
  ensure_user "spire-agent"
  install -d -m 0750 -o spire-agent -g spire-agent /etc/spire/agent /var/lib/spire/agent
  install -d -m 0755 -o spire-agent -g spire-agent /run/spire/sockets
  install -m 0640 -o root -g spire-agent "${REPO_ROOT}/configs/spire/agent-${NODE}.conf" /etc/spire/agent/agent.conf
  install -m 0644 "${REPO_ROOT}/systemd/spire-agent.service" /etc/systemd/system/spire-agent.service
fi

systemctl daemon-reload
