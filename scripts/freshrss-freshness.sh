#!/usr/bin/env bash
set -euo pipefail

directory=$1
now=$(date -u +%s)
cutoff=$((now - 8 * 86400))
for file in "$directory"/state-*.tar.gz; do
  [ -f "$file" ] || continue
  name=${file##*/}
  if [[ ! $name =~ ^state-([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z\.tar\.gz$ ]]; then
    continue
  fi
  stamp="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]} UTC"
  created=$(date -u -d "$stamp" +%s 2>/dev/null) || continue
  if (( created >= cutoff && created <= now )); then
    echo "FreshRSS archive is current: $file"
    exit 0
  fi
done
echo "No FreshRSS state archive created in the last eight days" >&2
exit 1
