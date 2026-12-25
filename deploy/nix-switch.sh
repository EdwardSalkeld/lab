#!/usr/bin/env bash
# Run on the orchestrator (fourth) by /opt/deploy/run.sh.
# SSHes each NixOS host as root; the forced command on the host's key runs the
# pinned, cache-only switch. One failing host does not stop the others.
# Hosts that declare lab secrets first fetch their new system and get its
# secrets from /opt/lab-secrets/push (docs/lab-secrets.md).
set -euo pipefail

usage() {
  echo 'usage: nix-switch <sha> <cache-name> <cache-public-key> <host>=<system-path>...' >&2
  exit 2
}

# Every target is fully qualified so the loop has no host-specific addressing
# logic. Falcon's Tailnet address is published through our managed DNS.
# This fixed list, not the request, decides which hosts fourth will touch.
# scripts/check-host-lists.py keeps it equal to the flake's hosts.
HOSTS=(
  falcon.ts.alcachofa.faith
  kite.int.alcachofa.faith
  magpie.int.alcachofa.faith
  partridge.int.alcachofa.faith
)

read -r -a args <<<"${SSH_ORIGINAL_COMMAND:-}"
job="${args[0]:-}"
sha="${args[1]:-}"
cache_name="${args[2]:-}"
cache_key="${args[3]:-}"
if [[ "$job" != nix-switch || ! "$sha" =~ ^[0-9a-f]{40}$ ||
      ! "$cache_name" =~ ^[a-z0-9][a-z0-9-]*$ ||
      ! "$cache_key" =~ ^[a-z0-9.-]+-1:[A-Za-z0-9+/=]+$ ]]; then
  usage
fi

declare -A PATHS=()
for pair in "${args[@]:4}"; do
  if [[ ! "$pair" =~ ^([a-z][a-z0-9-]*)=(/nix/store/[a-z0-9]{32}-[A-Za-z0-9.+_-]+)$ ]]; then
    echo "invalid host system: $pair" >&2
    exit 2
  fi
  host="${BASH_REMATCH[1]}"
  known=false
  for h in "${HOSTS[@]}"; do
    [[ "${h%%.*}" == "$host" ]] && known=true
  done
  if [[ "$known" != true || -v "PATHS[$host]" ]]; then
    echo "unknown or repeated host: $host" >&2
    exit 2
  fi
  PATHS[$host]="${BASH_REMATCH[2]}"
done
for h in "${HOSTS[@]}"; do
  if [[ ! -v "PATHS[${h%%.*}]" ]]; then
    echo "missing system path for ${h%%.*}" >&2
    usage
  fi
done

if ! git merge-base --is-ancestor "$sha" HEAD; then
  echo "refusing to deploy a commit outside current main: $sha" >&2
  exit 2
fi

KEY="${ONWARD_SSH_KEY:?dispatcher must set ONWARD_SSH_KEY}"
ssh_options=(
  -i "$KEY"
  -o IdentitiesOnly=yes
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=15
  -o ServerAliveInterval=15
  -o ServerAliveCountMax=3
)
PUSH=/opt/lab-secrets/push

rc=0

# A commit from before the manifest existed, or one where no host declares a
# file, deploys exactly as it did before lab secrets.
secret_hosts=()
manifest_ref="$sha:nixos/secrets-manifest.json"
if git cat-file -e "$manifest_ref" 2>/dev/null; then
  if declared="$(git show "$manifest_ref" | python3 -I -c '
import json, sys
for host, entry in sorted(json.load(sys.stdin).items()):
    if entry.get("files"):
        print(host)
')"; then
    for h in "${HOSTS[@]}"; do
      if grep -qx -- "${h%%.*}" <<<"$declared"; then
        secret_hosts+=("$h")
      fi
    done
  else
    echo "could not read the secrets manifest at ${sha}; not pushing secrets" >&2
    rc=1
  fi
fi

# A failed fetch or push still lets the switch run: the host keeps its
# current secrets, and lab-switch's health checks and rollback protect it.
if (( ${#secret_hosts[@]} )); then
  if ! sudo -n -l -u secrets "$PUSH" >/dev/null 2>&1; then
    echo "${PUSH} is not installed or sudo refuses to run it as secrets;" \
      "not pushing secrets for: ${secret_hosts[*]%%.*}" >&2
  else
    targets=()
    for h in "${secret_hosts[@]}"; do
      echo "==> fetch ${h} system for its secrets"
      if ssh -n "${ssh_options[@]}" \
           "root@${h}" lab-fetch "$sha" "$cache_name" "$cache_key" "${PATHS[${h%%.*}]}"; then
        targets+=(--target "${h%%.*}=${PATHS[${h%%.*}]}")
      else
        echo "    ${h} fetch FAILED; not pushing its secrets" >&2
        rc=1
      fi
    done
    if (( ${#targets[@]} )); then
      echo "==> push secrets"
      if ! sudo -n -u secrets "$PUSH" --sha "$sha" "${targets[@]}" </dev/null; then
        echo "    secrets push FAILED" >&2
        rc=1
      fi
    fi
  fi
fi

for h in "${HOSTS[@]}"; do
  echo "==> switch ${h} to ${sha}"
  system_path="${PATHS[${h%%.*}]}"
  # The system path is selected locally for this host.
  # shellcheck disable=SC2029
  if ssh "${ssh_options[@]}" \
       "root@${h}" lab-switch "$sha" "$cache_name" "$cache_key" "$system_path"; then
    echo "    ${h} ok"
  else
    echo "    ${h} FAILED" >&2
    rc=1
  fi
done
exit "${rc}"
