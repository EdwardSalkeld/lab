#!/usr/bin/env bash
# Regenerates nixos/secrets-manifest.json from the hosts' declared lab secrets.
# The flake's secrets-manifest check fails until it is re-run after a change.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
manifest="$root/nixos/secrets-manifest.json"
tmp="$(mktemp "$manifest.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
chmod 0644 "$tmp"
nix --extra-experimental-features 'nix-command flakes' eval --json \
  --no-update-lock-file "$root#labSecretsManifest" | jq -S . > "$tmp"
mv "$tmp" "$manifest"
