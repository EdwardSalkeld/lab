#!/usr/bin/env bash
# Moves every sops file in the repo to the hybrid (age1pq1) recipients and a
# fresh data key. Run from a checkout on the machine that holds a personal age
# identity. docs/sops-hybrid-keys.md is the runbook. Never prints secret values.
# Written for macOS's bash 3.2 and BSD tools as well as Linux.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/sops-hybrid-rekey.sh [--recipients FILE] --identity KEYFILE [--identity KEYFILE ...]
       scripts/sops-hybrid-rekey.sh --check --identity KEYFILE [--identity KEYFILE ...]

  --recipients FILE  lines of "<.sops.yaml anchor> <age1pq1 recipient>"; each
                     named anchor in .sops.yaml is set to that recipient.
                     Leave it out on a re-run once .sops.yaml is updated.
  --identity KEYFILE a hybrid age identity file (AGE-SECRET-KEY-PQ-1...).
                     Every file must decrypt with each one on its own.
  --check            change nothing; only check that every file has only
                     age1pq1 recipients from .sops.yaml and decrypts with
                     each --identity on its own.
EOF
  exit 2
}

# Paths are made absolute before the script moves to the repo root.
abs() {
  case $1 in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s/%s\n' "$PWD" "$1" ;;
  esac
}

recipients_file=
check_only=0
identities=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --recipients)
      [[ $# -ge 2 ]] || usage
      recipients_file=$(abs "$2")
      shift 2
      ;;
    --check)
      check_only=1
      shift
      ;;
    --identity)
      [[ $# -ge 2 ]] || usage
      identities+=("$(abs "$2")")
      shift 2
      ;;
    *) usage ;;
  esac
done
[[ ${#identities[@]} -gt 0 ]] || usage
[[ "$check_only" == 0 || -z "$recipients_file" ]] || usage

repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cd "$repo"
config=.sops.yaml

die() {
  echo "error: $*" >&2
  exit 1
}

command -v sops >/dev/null || die 'sops is not on PATH'
# The real binary, not a mise shim: the isolated checks below run sops with an
# empty HOME, where a shim cannot find its config.
sops=$(mise which sops 2>/dev/null || command -v sops)
sops_version=$("$sops" --disable-version-check --version 2>/dev/null | sed -nE 's/^sops ([0-9]+)\.([0-9]+)\.([0-9]+).*/\1 \2 \3/p' | head -n 1)
[[ -n "$sops_version" ]] || die 'could not read the sops version'
read -r sops_major sops_minor sops_patch <<<"$sops_version"
# Hybrid age keys need sops 3.12; 3.13.2 writes a wrong MAC for YAML lists
# with comments.
if [[ "$sops_major" -lt 3 ]] || { [[ "$sops_major" -eq 3 ]] && [[ "$sops_minor" -lt 12 ]]; } ||
  [[ "$sops_major.$sops_minor.$sops_patch" == 3.13.2 ]]; then
  die "sops $sops_major.$sops_minor.$sops_patch is not supported; use 3.13.3 or later"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/home"

for identity in "${identities[@]}"; do
  [[ -f "$identity" && -r "$identity" ]] || die "cannot read identity file $identity"
  grep -q '^AGE-SECRET-KEY-PQ-1' "$identity" || die "$identity has no hybrid (AGE-SECRET-KEY-PQ-1) identity"
done

# "<anchor> <recipient>" for each key defined in .sops.yaml.
anchors() {
  sed -nE 's/^[[:space:]]*-[[:space:]]+&([A-Za-z0-9_-]+)[[:space:]]+"?([^"]*)"?[[:space:]]*$/\1 \2/p' "$1"
}

is_hybrid_recipient() {
  [[ "$1" =~ ^age1pq1[02-9ac-hj-np-z]+$ ]]
}

if [[ -n "$recipients_file" ]]; then
  [[ -r "$recipients_file" ]] || die "cannot read $recipients_file"
  known=$(anchors "$config" | cut -d ' ' -f 1)
  : >"$tmp/pairs"
  # The || keeps a last line that has no newline.
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    read -r name recipient extra <<<"$line" || true
    [[ -z "${name:-}" || "$name" == \#* ]] && continue
    [[ -z "${extra:-}" ]] || die "$recipients_file: expected '<anchor> <recipient>' for $name"
    grep -qxF "$name" <<<"$known" || die "$recipients_file: $name is not a key anchor in $config"
    is_hybrid_recipient "$recipient" || die "$recipients_file: $name is not an age1pq1 recipient"
    if grep -q "^$name " "$tmp/pairs"; then
      die "$recipients_file: $name appears twice"
    fi
    if awk -v r="$recipient" '$2 == r { f = 1 } END { exit !f }' "$tmp/pairs"; then
      die "$recipients_file: $name has the same recipient as another anchor"
    fi
    echo "$name $recipient" >>"$tmp/pairs"
  done <"$recipients_file"
  [[ -s "$tmp/pairs" ]] || die "$recipients_file has no recipients"
fi

files=()
while IFS= read -r -d '' path; do
  [[ "$path" == "$config" ]] && continue
  if grep -qE '^sops:|^[[:space:]]*"sops":[[:space:]]*\{' "$path"; then
    files+=("$path")
  fi
done < <(git ls-files -z)
[[ ${#files[@]} -gt 0 ]] || die 'found no sops files'

if [[ "$check_only" == 0 ]]; then
  # Check everything decrypts before changing anything, so a run never leaves the
  # repo half moved because of a key that was missing from the start.
  echo "Checking ${#files[@]} files decrypt with the keys sops finds now..."
  # Lets a re-run decrypt files an earlier run already moved, while sops still
  # finds the old SSH key in ~/.ssh as usual.
  export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${identities[0]}}"
  failed=0
  for f in "${files[@]}"; do
    if ! "$sops" decrypt "$f" >/dev/null 2>"$tmp/err"; then
      echo "cannot decrypt $f:" >&2
      sed 's/^/  /' "$tmp/err" >&2
      failed=1
    fi
  done
  [[ "$failed" == 0 ]] || die 'fix the keys above before re-keying; nothing was changed'
fi

cp "$config" "$tmp/sops.yaml"
if [[ -s "$tmp/pairs" ]]; then
  awk '
    NR == FNR { recipient[$1] = $2; next }
    match($0, /^[[:space:]]*-[[:space:]]+&[A-Za-z0-9_-]+[[:space:]]/) {
      head = substr($0, 1, RLENGTH - 1)
      name = head
      sub(/^[[:space:]]*-[[:space:]]+&/, "", name)
      if (name in recipient) {
        print head " \"" recipient[name] "\""
        next
      }
    }
    { print }
  ' "$tmp/pairs" "$config" >"$tmp/sops.yaml"
fi

new_keys=$(anchors "$tmp/sops.yaml")
[[ -n "$new_keys" ]] || die "$config defines no keys"
while read -r name recipient; do
  is_hybrid_recipient "$recipient" || die "$config: $name has no age1pq1 recipient; add it to --recipients"
done <<<"$new_keys"
if ! cmp -s "$tmp/sops.yaml" "$config"; then
  cat "$tmp/sops.yaml" >"$config"
  echo "Updated $config."
fi

# Recipients from the sops metadata block only, so a value that happens to be
# called "recipient" is never matched.
file_recipients() {
  awk '
    /^sops:/ || /^[[:space:]]*"sops":[[:space:]]*\{/ { in_sops = 1 }
    in_sops && /^[[:space:]]*recipient:/ {
      sub(/^[[:space:]]*recipient:[[:space:]]*/, ""); gsub(/"/, ""); print; next
    }
    in_sops && /^[[:space:]]*"recipient":/ {
      sub(/^[[:space:]]*"recipient":[[:space:]]*"/, ""); sub(/".*$/, ""); print
    }
  ' "$1"
}

verify() {
  local f=$1 recipients recipient identity
  recipients=$(file_recipients "$f")
  [[ -n "$recipients" ]] || die "$f lists no age recipients"
  while read -r recipient; do
    is_hybrid_recipient "$recipient" || die "$f still has a classic recipient: ${recipient:0:40}..."
    awk -v r="$recipient" '$2 == r { found = 1 } END { exit !found }' <<<"$new_keys" ||
      die "$f has a recipient that is not in $config"
  done <<<"$recipients"

  for identity in "${identities[@]}"; do
    # Only this identity: no SSH keys from ~/.ssh and no default keys.txt.
    if ! env -i PATH="$PATH" HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/home" \
      SOPS_AGE_KEY_FILE="$identity" "$sops" decrypt "$f" >/dev/null 2>"$tmp/err"; then
      sed 's/^/  /' "$tmp/err" >&2
      die "$f does not decrypt with $identity alone"
    fi
  done
}

if [[ "$check_only" == 1 ]]; then
  for f in "${files[@]}"; do
    verify "$f"
  done
  echo "Checked ${#files[@]} files; each decrypts with every --identity on its own."
  exit 0
fi

count=0
for f in "${files[@]}"; do
  echo "Re-keying $f"
  "$sops" updatekeys -y "$f" >/dev/null 2>"$tmp/err" || {
    sed 's/^/  /' "$tmp/err" >&2
    die "updatekeys failed for $f"
  }
  "$sops" rotate -i "$f" >/dev/null 2>"$tmp/err" || {
    sed 's/^/  /' "$tmp/err" >&2
    die "rotate failed for $f"
  }
  verify "$f"
  count=$((count + 1))
done

echo "Re-keyed $count files; each decrypts with every --identity on its own."
echo 'Review with git diff --stat, then commit .sops.yaml and the files together.'
