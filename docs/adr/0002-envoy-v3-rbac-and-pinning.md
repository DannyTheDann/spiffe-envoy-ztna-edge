# ADR 0002: Envoy v1.40.2 SDS mTLS Pinning and L7 RBAC Enforcement

## Context

Trusting an entire SPIFFE trust domain (`ztna.lab`) without peer SAN pinning allows any compromised or unpinned workload inside `ztna.lab` to complete mTLS handshakes, while misconfigured gRPC HTTP/2 options on `spire_agent` or reversed HTTP filter ordering break SDS streaming or bypass L7 RBAC.

## Decision

1. Install `envoy-1.40.2-linux-x86_64` strictly from GitHub releases verified against `checksums.txt.asc`, and run Envoy with `--concurrency 1` (`MemoryHigh=96M`, `MemoryMax=128M`) to stay inside the 1024 MiB VPS budget.
2. Configure cluster `spire_agent` over `/run/spire/sockets/agent.sock` with `typed_extension_protocol_options` (`envoy.extensions.upstreams.http.v3.HttpProtocolOptions` + `explicit_http_config.http2_protocol_options: {}`).
3. Enforce `DownstreamTlsContext` with `require_client_certificate: true`, SDS leaf cert + trust bundle, and `combined_validation_context.default_validation_context.match_typed_subject_alt_names` (`san_type: URI`) pinning exact authorized peer SPIFFE IDs.
4. Set `forward_client_cert_details: SANITIZE_SET` (`uri: true`) and place `envoy.filters.http.rbac` strictly before `envoy.filters.http.router`, authorizing exact `principal_name`, `:method`, and `url_path` prefix rules.

## Rejected Alternatives

- Third-party APT packages or container sidecars: adds package source risk or Docker daemon RAM overhead (>150 MiB) incompatible with the 1 GB RAM ceiling.
- Trusting any `spiffe://ztna.lab/*` certificate in TLS and relying solely on L7 RBAC: widens TLS handshake attack surface to unpinned peers.
- Using deprecated `http2_protocol_options` top-level cluster field: triggers Envoy v3 deprecation failures under `envoy --mode validate -c`.

## Consequences

- Unpinned `ztna.lab` SPIFFE IDs fail during TLS handshake verification (`ssl.fail_verify_san`) before HTTP filters or upstream backends see any bytes.
- Attested peers passing mTLS remain restricted to explicitly allowed HTTP methods and paths (`403 Forbidden` otherwise).

## Verification Command

```bash
sudo bash drills/02-l7-path-method-rbac.sh && sudo bash drills/03-peer-pinning-rejection.sh
```
