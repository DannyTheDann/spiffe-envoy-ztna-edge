# ADR 0001: SPIRE v1.16.0 SDS Socket Traversal and Unix Binary Attestation

## Context

Running SPIRE `v1.16.0` and Envoy `v1.40.2` under `systemd` `ProtectSystem=strict` on 1 GB RAM Ubuntu 24.04 nodes introduces three failure modes:

1. Default `spire-agent` `RuntimeDirectoryMode` or restrictive `UMask=0077` prevents the non-root `envoy` user from traversing `/run/spire/sockets` to connect to `agent.sock`.
2. Setting `ProtectProc=invisible` or omitting `CAP_SYS_PTRACE` and `CAP_DAC_READ_SEARCH` blocks `spire-agent` from inspecting `/proc/<pid>/exe` across UIDs during `WorkloadAttestor "unix"` attestation.
3. The default `WorkloadAttestor "unix"` size limit (`40 MiB` or lower) rejects hashing the static `envoy-1.40.2-linux-x86_64` binary (~100+ MiB).

## Decision

1. Pin SPIRE `v1.16.0` musl (`spire-1.16.0-linux-amd64-musl.tar.gz`) verified against `spire-1.16.0-linux-amd64-musl_sha256sum.txt` (`7bcf5e167151a1fc58293768462b44e155ba8784214582aefa6adf18c633d1d5`).
2. Configure `spire-server` on `vps3-edge-b` (`10.200.0.3:8081`) with SQLite3, disk `KeyManager`, `default_x509_svid_ttl = "1h"` (`120s` in rotation drill), non-reserved node alias SPIFFE IDs (`spiffe://ztna.lab/node/...`) mapping to `join_token` agents under `spiffe://ztna.lab/spire/agent/join_token/<token>`, and Prometheus telemetry at `127.0.0.1:9988` (`metrics_path: '/'`).
3. Configure `spire-agent` on all nodes with `KeyManager "memory"` (zero agent or workload private keys written to disk) and `WorkloadAttestor "unix"` (`discover_workload_path = true`, `workload_size_limit = 209715200`).
4. Configure `spire-agent.service` with `RuntimeDirectory=spire/sockets`, `RuntimeDirectoryMode=0755`, `CapabilityBoundingSet=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH`, `AmbientCapabilities=CAP_SYS_PTRACE CAP_DAC_READ_SEARCH`, omitting `UMask=0077` and `ProtectProc=invisible`.
5. Grant `envoy.service` `ReadWritePaths=/var/log/envoy /run/spire/sockets` so Envoy opens `/run/spire/sockets/agent.sock` under `ProtectSystem=strict`.

## Rejected Alternatives

- Storing short-lived SVIDs on tmpfs or disk via `spire-agent api fetch` cron jobs: forces periodic proxy reloads and exposes private key files on disk.
- Running `spire-agent` as `root`: violates least privilege when `CAP_SYS_PTRACE` + `CAP_DAC_READ_SEARCH` ambient capabilities suffice for non-root `/proc/<pid>/exe` hashing.
- Default `workload_size_limit`: fails silently or logs checksum skip for static Envoy binaries exceeding the limit.

## Consequences

- `envoy` connects over `/run/spire/sockets/agent.sock` without root privileges and rotates certificates in memory across short TTLs (`120s` in drill, `1h` in normal operation).
- Any standalone ELF workload binary must match both `unix:uid` and `unix:sha256`; mutating 1 byte (`\x00`) immediately revokes eligibility for SVID issuance.

## Verification Command

```bash
sudo bash drills/01-zero-disk-svid-rotation.sh && sudo bash drills/04-binary-integrity-failure.sh
```
