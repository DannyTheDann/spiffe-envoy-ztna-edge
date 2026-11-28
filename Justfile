set shell := ["bash", "-euo", "pipefail", "-c"]

# Validate shell scripts, YAML configs, LF line endings, and Envoy/nftables configs on Linux.
validate:
    bash scripts/validate-static.sh

# Execute all four isolated SPIRE and Envoy ZTNA fault drills (Ubuntu 24.04 root).
drill:
    bash drills/01-zero-disk-svid-rotation.sh
    bash drills/02-l7-path-method-rbac.sh
    bash drills/03-peer-pinning-rejection.sh
    bash drills/04-binary-integrity-failure.sh

# Run short-lived SVID rotation drill with continuous mTLS probes.
rotate-check:
    bash drills/01-zero-disk-svid-rotation.sh

# Remove transient local logs, PIDs, backups, and SQLite databases.
clean:
    find . -path '*/.git' -prune -o -type f \( -name '*.log' -o -name '*.pid' -o -name '*.bak' -o -name '*.tmp' -o -name '*.db' -o -name '*.sqlite3' \) -delete
