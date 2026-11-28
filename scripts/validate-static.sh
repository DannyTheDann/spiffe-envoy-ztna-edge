#!/usr/bin/env bash
set -euo pipefail

# Static verification script invoked by `just validate`.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

augment_tool_path() {
  if [[ -n ${LOCALAPPDATA:-} ]]; then
    local pkg_root="${LOCALAPPDATA}/Microsoft/WinGet/Packages"
    local links_dir="${LOCALAPPDATA}/Microsoft/WinGet/Links"
    local d
    [[ -d $links_dir ]] && PATH="${links_dir}:${PATH}"
    if [[ -d $pkg_root ]]; then
      for d in "$pkg_root"/koalaman.shellcheck_* "$pkg_root"/mvdan.shfmt_*; do
        [[ -d $d ]] && PATH="${d}:${PATH}"
      done
    fi
  fi
  if [[ -n ${USERPROFILE:-} && -d "${USERPROFILE}/.local/bin" ]]; then
    PATH="${USERPROFILE}/.local/bin:${PATH}"
  fi
  export PATH
}

check_lf() {
  local py=""
  if command -v python3 >/dev/null 2>&1; then
    py="python3"
  elif command -v python >/dev/null 2>&1; then
    py="python"
  else
    echo "Missing python/python3 for LF line-ending check" >&2
    return 1
  fi

  "$py" - "$REPO_ROOT" <<'PY'
import os
import sys

root = sys.argv[1]
exts = (".sh", ".conf", ".service", ".yml", ".yaml", ".nft")
targets = []
for dirpath, _, filenames in os.walk(root):
    rel_parts = os.path.relpath(dirpath, root).split(os.sep)
    if ".git" in rel_parts:
        continue
    for name in filenames:
        if name == "Justfile" or name.endswith(exts):
            targets.append(os.path.join(dirpath, name))

crlf = []
for path in sorted(targets):
    with open(path, "rb") as fh:
        if b"\r\n" in fh.read():
            crlf.append(path)

if crlf:
    print("CRLF detected in:", crlf, file=sys.stderr)
    sys.exit(1)
print(f"LF check passed ({len(targets)} files)")
PY
}

main() {
  augment_tool_path
  check_lf

  local -a sh_files=()
  local -a yml_files=()
  local f

  while IFS= read -r -d '' f; do
    sh_files+=("$f")
  done < <(find "$REPO_ROOT" -path '*/.git' -prune -o -type f -name '*.sh' -print0 | LC_ALL=C sort -z)

  while IFS= read -r -d '' f; do
    yml_files+=("$f")
  done < <(find "$REPO_ROOT" -path '*/.git' -prune -o -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 | LC_ALL=C sort -z)

  shellcheck -S warning "${sh_files[@]}"
  shfmt -d -i 2 "${sh_files[@]}"
  yamllint -d relaxed "${yml_files[@]}"
  echo "Static linters passed (${#sh_files[@]} .sh, ${#yml_files[@]} .yml/.yaml)"

  if [[ "$(uname -s)" != "Linux" ]]; then
    echo "Pending Ubuntu 24.04: envoy --mode validate -c, nft -c -f, and 4 ZTNA drills"
    return 0
  fi

  if command -v envoy >/dev/null 2>&1; then
    local cfg
    for cfg in "${REPO_ROOT}"/configs/envoy/*.yaml; do
      envoy --mode validate -c "$cfg"
    done
  else
    echo "Pending Ubuntu 24.04: envoy not installed"
  fi

  if command -v nft >/dev/null 2>&1; then
    local ruleset
    for ruleset in "${REPO_ROOT}"/configs/nftables/*.nft; do
      if [[ $EUID -eq 0 ]]; then
        nft -c -f "$ruleset"
      elif sudo -n true 2>/dev/null; then
        sudo nft -c -f "$ruleset"
      else
        echo "Skipping nft -c -f (requires root/sudo)"
        break
      fi
    done
  else
    echo "Pending Ubuntu 24.04: nft not installed"
  fi
}

main "$@"
