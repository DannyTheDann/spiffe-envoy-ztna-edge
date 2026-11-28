# Runbook: SPIRE and Envoy ZTNA Operations

## 1. Binary Installation and Verification

Install SPIRE `v1.16.0` (verified against pinned SHA-256) and Envoy `v1.40.2` (verified against `checksums.txt.asc`):

```bash
sudo ./scripts/install-spire.sh --role both --node vps3-edge-b
sudo ./scripts/install-envoy.sh --node vps3-edge-b
```

On `vps1-hub` and `vps2-edge-a`, pass `--role agent --node <host>`.

## 2. Node Enrollment and Static Checks

Register agent join tokens and Envoy `unix:uid` + `unix:sha256` workload entries on `vps3-edge-b`:

```bash
sudo ./scripts/enroll-nodes.sh
```

Run local static validation or Ubuntu 24.04 drills via `Justfile`:

```bash
just validate
sudo just drill
sudo just rotate-check
```

## 3. Three Diagnostic Views

1. Identity plane: `sudo spire-server entry show -socketPath /run/spire/server/api.sock`, `sudo -u envoy spire-agent api fetch x509 -socketPath /run/spire/sockets/agent.sock`
2. Proxy and certificate plane: `curl -s 127.0.0.1:9901/certs`, `curl -s 127.0.0.1:9901/stats/prometheus | grep -E 'ssl\.handshake|ssl\.fail|rbac'`
3. Hardening and process state: `systemd-analyze security spire-server.service spire-agent.service envoy.service`, `getpcaps "$(pgrep -x envoy)"`, `sudo journalctl -u spire-agent -n 50`
