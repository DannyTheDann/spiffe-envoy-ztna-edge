# Verification Evidence

Populate this directory with live captures from Ubuntu 24.04 CI or Gate 3 VPS cutover:

- `spire-entries.txt`: `spire-server entry show` and `spire-agent api fetch x509` outputs
- `envoy-certs-rotation.txt`: `127.0.0.1:9901/certs` snapshots showing `valid_from` and `expiration_time` rollover
- `envoy-stats-rbac.txt`: `127.0.0.1:9901/stats/prometheus` `ssl.handshake` and `rbac` counters
- `systemd-security.txt`: `systemd-analyze security` scores and `getpcaps` process output
- `ci-drill-summary.txt`: output from `sudo just drill`
