#!/usr/bin/env bash
set -euo pipefail

# Shared helpers for isolated SPIRE v1.16.0 and Envoy v1.40.2 ZTNA drills.

WORK_DIR="$(mktemp -d /tmp/ztna-drill.XXXXXX)"
SERVER_SOCK="${WORK_DIR}/server.sock"
AGENT_SOCK="${WORK_DIR}/agent.sock"
AGENT_LOG="${WORK_DIR}/agent.log"
SERVER_LOG="${WORK_DIR}/server.log"
BACKEND_LOG="${WORK_DIR}/backend.log"
TRACKED_PIDS=()

cleanup_drill() {
  local pid
  for pid in "${TRACKED_PIDS[@]:-}"; do
    if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -rf "$WORK_DIR"
}

register_cleanup() {
  trap cleanup_drill EXIT
}

require_drill_deps() {
  if [[ "$(uname -s)" != "Linux" ]]; then
    echo "ZTNA drills require Linux (Ubuntu 24.04)" >&2
    exit 1
  fi
  if [[ $EUID -ne 0 ]]; then
    echo "ZTNA drills must run as root" >&2
    exit 1
  fi
  local bin
  for bin in "$@"; do
    if ! command -v "$bin" >/dev/null 2>&1; then
      echo "Missing required tool: $bin" >&2
      exit 1
    fi
  done
}

start_spire_stack() {
  local svid_ttl="${1:-1h}"
  local token
  local spire_server_bin
  local bundle_path="${WORK_DIR}/bundle.pem"
  spire_server_bin="$(command -v spire-server)"

  mkdir -p "${WORK_DIR}/server-data" "${WORK_DIR}/agent-data"

  cat <<EOF >"${WORK_DIR}/server.conf"
server {
  bind_address = "127.0.0.1"
  bind_port = "8081"
  socket_path = "${SERVER_SOCK}"
  trust_domain = "ztna.lab"
  data_dir = "${WORK_DIR}/server-data"
  log_level = "DEBUG"
  ca_ttl = "24h"
  default_x509_svid_ttl = "${svid_ttl}"
}

plugins {
  DataStore "sql" {
    plugin_data {
      database_type = "sqlite3"
      connection_string = "${WORK_DIR}/server-data/datastore.sqlite3"
    }
  }
  NodeAttestor "join_token" {
    plugin_data {}
  }
  KeyManager "disk" {
    plugin_data {
      keys_path = "${WORK_DIR}/server-data/keys.json"
    }
  }
}

telemetry {
  Prometheus {
    host = "127.0.0.1"
    port = 9988
  }
}
EOF

  spire-server run -config "${WORK_DIR}/server.conf" >"$SERVER_LOG" 2>&1 &
  TRACKED_PIDS+=("$!")

  for _ in $(seq 1 30); do
    if spire-server healthcheck -socketPath "$SERVER_SOCK" >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done
  "$spire_server_bin" healthcheck -socketPath "$SERVER_SOCK" >/dev/null
  "$spire_server_bin" bundle show -socketPath "$SERVER_SOCK" -format pem >"$bundle_path"

  token="$("$spire_server_bin" token generate -socketPath "$SERVER_SOCK" \
    -spiffeID "spiffe://ztna.lab/node/drill" | awk '/Token:/ {print $2}')"

  cat <<EOF >"${WORK_DIR}/agent.conf"
agent {
  data_dir = "${WORK_DIR}/agent-data"
  log_level = "DEBUG"
  server_address = "127.0.0.1"
  server_port = "8081"
  socket_path = "${AGENT_SOCK}"
  trust_domain = "ztna.lab"
  trust_bundle_path = "${bundle_path}"
}

plugins {
  NodeAttestor "join_token" {
    plugin_data {}
  }
  KeyManager "memory" {
    plugin_data {}
  }
  WorkloadAttestor "unix" {
    plugin_data {
      discover_workload_path = true
      workload_size_limit = 209715200
    }
  }
}
EOF

  spire-agent run -config "${WORK_DIR}/agent.conf" -joinToken "$token" >"$AGENT_LOG" 2>&1 &
  TRACKED_PIDS+=("$!")

  for _ in $(seq 1 30); do
    if spire-agent healthcheck -socketPath "$AGENT_SOCK" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done

  echo "spire-agent failed healthcheck (log follows):" >&2
  cat "$AGENT_LOG" >&2
  return 1
}

register_envoy_workload() {
  local spiffe_id="$1"
  local bin_path="${2:-/usr/local/bin/envoy}"
  local uid_num
  local bin_sha
  uid_num="$(id -u)"
  bin_sha="$(sha256sum "$bin_path" | awk '{print $1}')"

  spire-server entry create -socketPath "$SERVER_SOCK" \
    -spiffeID "$spiffe_id" \
    -parentID "spiffe://ztna.lab/node/drill" \
    -selector "unix:uid:${uid_num}" \
    -selector "unix:sha256:${bin_sha}" >/dev/null
}

start_backend_http() {
  local port="${1:-18090}"
  : >"$BACKEND_LOG"
  python3 - "$port" "$BACKEND_LOG" <<'PY' &
import http.server
import sys

port = int(sys.argv[1])
log_path = sys.argv[2]

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(f"GET {self.path} xfcc={self.headers.get('x-forwarded-client-cert', '')}\n")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"status":"ok"}\n')

    def do_POST(self):
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(f"POST {self.path}\n")
        self.send_response(200)
        self.end_headers()

    def log_message(self, format, *args):
        return

http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
PY
  TRACKED_PIDS+=("$!")

  for _ in $(seq 1 20); do
    if curl -fsS "http://127.0.0.1:${port}/api/v1/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.2
  done
  echo "Backend HTTP server failed to start on $port" >&2
  return 1
}

write_envoy_server_conf() {
  local out="$1"
  local admin_port="$2"
  local listen_port="$3"
  local backend_port="$4"

  cat <<EOF >"$out"
node:
  id: drill-server
  cluster: ztna-edge

admin:
  address:
    socket_address:
      address: 127.0.0.1
      port_value: ${admin_port}

static_resources:
  clusters:
    - name: spire_agent
      connect_timeout: 1s
      type: STATIC
      typed_extension_protocol_options:
        envoy.extensions.upstreams.http.v3.HttpProtocolOptions:
          "@type": type.googleapis.com/envoy.extensions.upstreams.http.v3.HttpProtocolOptions
          explicit_http_config:
            http2_protocol_options: {}
      load_assignment:
        cluster_name: spire_agent
        endpoints:
          - lb_endpoints:
              - endpoint:
                  address:
                    pipe:
                      path: ${AGENT_SOCK}

    - name: local_backend
      connect_timeout: 1s
      type: STATIC
      load_assignment:
        cluster_name: local_backend
        endpoints:
          - lb_endpoints:
              - endpoint:
                  address:
                    socket_address:
                      address: 127.0.0.1
                      port_value: ${backend_port}

  listeners:
    - name: ztna_mtls_ingress
      address:
        socket_address:
          address: 127.0.0.1
          port_value: ${listen_port}
      filter_chains:
        - transport_socket:
            name: envoy.transport_sockets.tls
            typed_config:
              "@type": type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext
              require_client_certificate: true
              common_tls_context:
                tls_certificate_sds_secret_configs:
                  - name: spiffe://ztna.lab/workload/vps1-hub
                    sds_config:
                      resource_api_version: V3
                      api_config_source:
                        api_type: GRPC
                        transport_api_version: V3
                        grpc_services:
                          - envoy_grpc:
                              cluster_name: spire_agent
                combined_validation_context:
                  default_validation_context:
                    match_typed_subject_alt_names:
                      - san_type: URI
                        matcher:
                          exact: spiffe://ztna.lab/workload/vps2-edge-a
                  validation_context_sds_secret_config:
                    name: spiffe://ztna.lab
                    sds_config:
                      resource_api_version: V3
                      api_config_source:
                        api_type: GRPC
                        transport_api_version: V3
                        grpc_services:
                          - envoy_grpc:
                              cluster_name: spire_agent
          filters:
            - name: envoy.filters.network.http_connection_manager
              typed_config:
                "@type": type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager
                stat_prefix: ztna_ingress
                forward_client_cert_details: SANITIZE_SET
                set_current_client_cert_details:
                  uri: true
                route_config:
                  name: ztna_routes
                  virtual_hosts:
                    - name: ztna_service
                      domains:
                        - "*"
                      routes:
                        - match:
                            prefix: /
                          route:
                            cluster: local_backend
                http_filters:
                  - name: envoy.filters.http.rbac
                    typed_config:
                      "@type": type.googleapis.com/envoy.extensions.filters.http.rbac.v3.RBAC
                      rules:
                        action: ALLOW
                        policies:
                          allow-edge-health:
                            permissions:
                              - and_rules:
                                  rules:
                                    - header:
                                        name: ":method"
                                        string_match:
                                          exact: GET
                                    - url_path:
                                        path:
                                          prefix: /api/v1/
                            principals:
                              - authenticated:
                                  principal_name:
                                    exact: spiffe://ztna.lab/workload/vps2-edge-a
                  - name: envoy.filters.http.router
                    typed_config:
                      "@type": type.googleapis.com/envoy.extensions.filters.http.router.v3.Router
EOF
}

write_envoy_client_conf() {
  local out="$1"
  local admin_port="$2"
  local local_port="$3"
  local target_port="$4"
  local client_spiffe_id="$5"

  cat <<EOF >"$out"
node:
  id: drill-client-${admin_port}
  cluster: ztna-edge

admin:
  address:
    socket_address:
      address: 127.0.0.1
      port_value: ${admin_port}

static_resources:
  clusters:
    - name: spire_agent
      connect_timeout: 1s
      type: STATIC
      typed_extension_protocol_options:
        envoy.extensions.upstreams.http.v3.HttpProtocolOptions:
          "@type": type.googleapis.com/envoy.extensions.upstreams.http.v3.HttpProtocolOptions
          explicit_http_config:
            http2_protocol_options: {}
      load_assignment:
        cluster_name: spire_agent
        endpoints:
          - lb_endpoints:
              - endpoint:
                  address:
                    pipe:
                      path: ${AGENT_SOCK}

    - name: ztna_upstream
      connect_timeout: 1s
      type: STATIC
      load_assignment:
        cluster_name: ztna_upstream
        endpoints:
          - lb_endpoints:
              - endpoint:
                  address:
                    socket_address:
                      address: 127.0.0.1
                      port_value: ${target_port}
      transport_socket:
        name: envoy.transport_sockets.tls
        typed_config:
          "@type": type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext
          common_tls_context:
            tls_certificate_sds_secret_configs:
              - name: ${client_spiffe_id}
                sds_config:
                  resource_api_version: V3
                  api_config_source:
                    api_type: GRPC
                    transport_api_version: V3
                    grpc_services:
                      - envoy_grpc:
                          cluster_name: spire_agent
            combined_validation_context:
              default_validation_context:
                match_typed_subject_alt_names:
                  - san_type: URI
                    matcher:
                      exact: spiffe://ztna.lab/workload/vps1-hub
              validation_context_sds_secret_config:
                name: spiffe://ztna.lab
                sds_config:
                  resource_api_version: V3
                  api_config_source:
                    api_type: GRPC
                    transport_api_version: V3
                    grpc_services:
                      - envoy_grpc:
                          cluster_name: spire_agent

  listeners:
    - name: local_egress
      address:
        socket_address:
          address: 127.0.0.1
          port_value: ${local_port}
      filter_chains:
        - filters:
            - name: envoy.filters.network.http_connection_manager
              typed_config:
                "@type": type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager
                stat_prefix: ztna_egress
                route_config:
                  name: egress_routes
                  virtual_hosts:
                    - name: egress_vh
                      domains:
                        - "*"
                      routes:
                        - match:
                            prefix: /
                          route:
                            cluster: ztna_upstream
                http_filters:
                  - name: envoy.filters.http.router
                    typed_config:
                      "@type": type.googleapis.com/envoy.extensions.filters.http.router.v3.Router
EOF
}

start_envoy_instance() {
  local name="$1"
  local conf="$2"
  local admin_port="$3"
  local base_id="$4"
  local log_file="${WORK_DIR}/envoy-${name}.log"

  envoy --mode validate -c "$conf" >/dev/null
  envoy -c "$conf" --concurrency 1 --base-id "$base_id" >"$log_file" 2>&1 &
  local pid="$!"
  TRACKED_PIDS+=("$pid")
  echo "$pid" >"${WORK_DIR}/envoy-${name}.pid"

  for _ in $(seq 1 40); do
    if curl -fsS "http://127.0.0.1:${admin_port}/ready" 2>/dev/null | grep -q "LIVE"; then
      return 0
    fi
    sleep 0.5
  done

  echo "Envoy ${name} failed to reach LIVE (log follows):" >&2
  cat "$log_file" >&2
  return 1
}

print_diagnostic_views() {
  local admin_port="$1"
  local envoy_pid=""
  [[ -f "${WORK_DIR}/envoy-server.pid" ]] && envoy_pid="$(cat "${WORK_DIR}/envoy-server.pid")"

  echo "--- [View 1: Identity Plane] ---"
  spire-server entry show -socketPath "$SERVER_SOCK" || true
  spire-agent api fetch x509 -socketPath "$AGENT_SOCK" -silent 2>/dev/null || true

  echo "--- [View 2: Proxy / Cert Plane] ---"
  curl -s "http://127.0.0.1:${admin_port}/certs" || true
  curl -s "http://127.0.0.1:${admin_port}/stats" | grep -E 'ssl\.(handshake|fail|connection_error)|rbac' || true

  echo "--- [View 3: Hardening / Process] ---"
  if [[ -d /run/systemd/system ]] && command -v systemd-analyze >/dev/null 2>&1; then
    systemd-analyze security envoy.service 2>/dev/null | head -n 5 || true
  fi
  if [[ -n $envoy_pid && -r "/proc/${envoy_pid}/status" ]]; then
    grep -E 'Uid:|Cap(Prm|Eff|Bnd):' "/proc/${envoy_pid}/status" || true
  fi
  tail -n 20 "$AGENT_LOG" || true
}
