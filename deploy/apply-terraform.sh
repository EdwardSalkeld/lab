#!/usr/bin/env bash
# Run on the orchestrator (fourth) by /opt/deploy/run.sh.
# Applies the lab terraform (Proxmox VMs). State is in an R2 bucket; its
# endpoint and access key come from /var/lib/deploy/creds/lab.env.
# Safety: a plan is rejected rather than auto-applied if it would create,
# delete, replace or forget a protected VM, or change one in place in a way that
# terraform/vm-update-allowlist does not allow.
set -euo pipefail

for name in AWS_ENDPOINT_URL_S3 AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
  : "${!name:?$name missing - the state bucket needs it in creds/lab.env}"
done

exec 8>"../lab-terraform.lock"
flock -w 1800 8

terraform -chdir=terraform init -input=false

plan_file="$(mktemp)"
plan_json="$(mktemp)"
trap 'rm -f "$plan_file" "$plan_json"' EXIT

# The Proxmox provider has previously turned a Luna authorization failure
# during refresh into a missing Kite VM. Apply an exact, non-refreshing plan
# so that failure cannot discard state and turn into a replacement create.
terraform -chdir=terraform plan -input=false -refresh=false -out="$plan_file"
terraform -chdir=terraform show -json "$plan_file" >"$plan_json"
bash deploy/assert-safe-terraform-plan.sh "$plan_json"
terraform -chdir=terraform apply -input=false "$plan_file"
