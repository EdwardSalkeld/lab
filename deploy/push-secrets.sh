#!/usr/bin/env bash
# Run on the orchestrator (fourth) by /opt/deploy/run.sh.
# Pushes every host that declares lab secrets the secrets of the system it runs
# now. The push runs as the secrets user, the only one that can read the
# secrets store.
set -euo pipefail

push=/opt/lab-secrets/push
if ! sudo -n -l -u secrets "$push" >/dev/null 2>&1; then
  echo "${push} is not installed or sudo refuses to run it as secrets" >&2
  exit 1
fi
exec sudo -n -u secrets "$push" </dev/null
