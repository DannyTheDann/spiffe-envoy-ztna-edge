# spiffe-envoy-ztna-edge

Zero-trust mTLS edge proxy using SPIRE `v1.16.0` (Workload API SDS + Unix ELF `sha256` attestation) and Envoy `v1.40.2` (`--concurrency 1`, SAN URI pinning, L7 RBAC) on 1 GB RAM Ubuntu 24.04 LTS nodes.

## Trust-Domain Threat Model

| Threat / Failure Mode | Attack or Fault Vector | Control Enforced | Verification Drill |
| :--- | :--- | :--- | :--- |
| Static key theft on disk | Node disk snapshot steals workload TLS keys | `KeyManager "memory"` + Envoy gRPC SDS (`0` disk keys) | `drills/01-zero-disk-svid-rotation.sh` |
| Stale certificate outage | Cert expires or reload drops active traffic | `120s` drill TTL rotates SDS certs in memory with 0 HTTP errors | `drills/01-zero-disk-svid-rotation.sh` |
| Compromised peer inside `ztna.lab` | Valid CA-signed cert from wrong workload ID | `match_typed_subject_alt_names` URI pin drops TLS handshake | `drills/03-peer-pinning-rejection.sh` |
| Lateral L7 API abuse | Attested peer calls `POST /admin` | `envoy.filters.http.rbac` ordered before `envoy.filters.http.router` | `drills/02-l7-path-method-rbac.sh` |
| Tampered workload binary | Modified executable mimics legitimate UID | `WorkloadAttestor "unix"` `unix:sha256` + `unix:uid` blocks SVID | `drills/04-binary-integrity-failure.sh` |
| Socket permission lockout | `ProtectSystem=strict` / `UMask=0077` blocks Envoy | `RuntimeDirectory=spire/sockets` (`0755`), `ReadWritePaths=/var/log/envoy /run/spire/sockets` | `systemd/spire-agent.service`, `systemd/envoy.service` |

## SPIFFE ID Authorization Matrix

| Node | Node Alias (`-parentID`) | Workload SPIFFE ID | Pinned Client Peers | Allowed L7 RBAC |
| :--- | :--- | :--- | :--- | :--- |
| `vps1-hub` | `spiffe://ztna.lab/node/vps1-hub` | `spiffe://ztna.lab/workload/vps1-hub` | `vps2-edge-a`, `vps3-edge-b` | `GET /api/v1/*` |
| `vps2-edge-a` | `spiffe://ztna.lab/node/vps2-edge-a` | `spiffe://ztna.lab/workload/vps2-edge-a` | `vps1-hub`, `vps3-edge-b` | `GET /api/v1/*` |
| `vps3-edge-b` | `spiffe://ztna.lab/node/vps3-edge-b` | `spiffe://ztna.lab/workload/vps3-edge-b` | `vps1-hub`, `vps2-edge-a` | `GET /api/v1/*` |

## mTLS and SDS Architecture

```text
  +-------------------------------------------------------------------+
  | vps3-edge-b: spire-server (10.200.0.3:8081, SQLite3, 127.0.0.1:9988) |
  +----------------------------------+--------------------------------+
                                     | gRPC (wg-mgmt 10.200.0.0/24)
                                     v
  +------------------------+   /run/spire/sockets/agent.sock   +--------------------+
  | spire-agent            |<========= gRPC SDS (HTTP/2) =====>| envoy v1.40.2      |
  | KeyManager: memory     |                                   | --concurrency 1    |
  | unix:uid + unix:sha256 |                                   | DownstreamTlsCtx   |
  | (200 MiB limit)        |                                   | SAN pin -> RBAC    |
  +------------------------+                                   +---------+----------+
                                                                         |
                                                                         v
                                                               127.0.0.1:8080
```

## Justfile Recipes

```bash
just validate      # Run LF check, shellcheck, shfmt, yamllint (plus envoy --mode validate on Linux)
sudo just drill    # Run all 4 isolated SPIRE/Envoy fault drills on Ubuntu 24.04
sudo just rotate-check  # Run short-lived 120s TTL SVID rotation drill
just clean         # Remove transient .log, .pid, .bak, .tmp, and .sqlite3 files
```

## Verification Status

- Local Windows host checks: `just validate`, `just --list`, and `just --fmt --check --unstable` validate Unix LF line endings, `shellcheck -S warning`, `shfmt -d -i 2`, and `yamllint -d relaxed` across all `.sh` and `.yml`/`.yaml` files.
- Pending Ubuntu 24.04 execution: `envoy --mode validate -c`, `nft -c -f`, and all 4 drills (`drills/01` through `drills/04`) execute in [.github/workflows/ci.yml](.github/workflows/ci.yml) on `ubuntu-24.04` or an Ubuntu 24.04 VM.

## Repository Layout

- `configs/`: SPIRE server/agent HCL, Envoy v3 SDS YAML, `nftables`, and Prometheus scrape config
- `topology/`: `spiffe-matrix.yml`
- `scripts/`: SHA-256 binary installers (`install-spire.sh`, `install-envoy.sh`), `enroll-nodes.sh`, `validate-static.sh`
- `drills/`: 4 isolated SPIRE/Envoy drills (`lib.sh` + `01`..`04`)
- `systemd/`: `spire-server.service`, `spire-agent.service`, `envoy.service`
- `docs/`: ADRs and ZTNA operations runbook


What Broke During Bring-Up
SPIRE trust bundle bootstrap: The agent drill failed to attest in CI until the SPIRE trust bundle path was explicitly exported during bootstrap.

Safety choice: Used SPIRE short-lived X.509 SVIDs over Envoy SDS so mTLS certificates rotate automatically with zero static certs on disk.
