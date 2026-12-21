#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
mode="--dry-run"
env_file=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --apply)
      mode=""
      shift
      ;;
    --dry-run)
      mode="--dry-run"
      shift
      ;;
    *)
      env_file="$1"
      shift
      ;;
  esac
done

if [ -z "$env_file" ]; then
  echo "usage: $0 [--dry-run|--apply] <env file>" >&2
  exit 2
fi

work_dir="$(mktemp -d)"
state_dir="$repo_root/.bitwarden-mirror-state"
mkdir -p "$state_dir"

cleanup() {
  rm -rf "$work_dir"
}
trap cleanup EXIT

# Take each value literally, as the line's text after the first "=", rather
# than sourcing the file as shell.
for name in SOURCE_BW_CLIENTID SOURCE_BW_CLIENTSECRET SOURCE_BW_MASTER_PASSWORD \
  DEST_BW_CLIENTID DEST_BW_CLIENTSECRET DEST_BW_MASTER_PASSWORD; do
  value="$(sed -n "s/^${name}=//p" "$env_file" | head -n 1)"
  if [ -z "$value" ]; then
    echo "$env_file does not set $name" >&2
    exit 2
  fi
  export "$name=$value"
done

cd "$repo_root/tools/bitwarden-mirror"
go run ./cmd/bitwarden-mirror \
  ${mode:+"$mode"} \
  --work-dir "$work_dir" \
  --state-dir "$state_dir"
