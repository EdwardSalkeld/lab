#!/usr/bin/env bash
# Reject Terraform plans that would create, delete, replace or forget a
# protected VM, or change one in place in a way that terraform/vm-update-allowlist does not allow.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $(basename "$0") PLAN_JSON [ALLOWLIST]" >&2
  exit 2
fi

plan_json="$1"
allowlist="${2:-$(dirname -- "${BASH_SOURCE[0]}")/../terraform/vm-update-allowlist}"

unsafe_changes="$(jq -r '
    .resource_changes[]?
    | select(
        .address == "proxmox_virtual_environment_vm.kite"
        or .address == "proxmox_virtual_environment_vm.magpie"
        or .address == "proxmox_virtual_environment_vm.heron"
        or .address == "proxmox_virtual_environment_vm.partridge"
      )
    | select(any(.change.actions[]; . == "create" or . == "delete" or . == "forget"))
    # Bootstrap only. Remove this exception once Heron has a Proxmox ID.
    | select(.address != "proxmox_virtual_environment_vm.heron" or .change.actions != ["create"])
    | "\(.address): \(.change.actions | join(","))"
  ' "$plan_json")"

if [[ -n "$unsafe_changes" ]]; then
  echo "refusing Terraform plan that creates, deletes, replaces, or forgets a protected VM:" >&2
  printf '%s\n' "$unsafe_changes" >&2
  exit 1
fi

# An in-place update is how a VM attached to the wrong resource address would
# show up, for example after an import with the wrong ID: the plan would rename
# or resize it rather than replace it. So every changed top-level attribute
# must be allowed by name. reboot_after_update is always allowed because it
# only tells the provider how to apply later changes and sends nothing to
# Proxmox.
unsafe_updates="$(jq -r --rawfile allowlist "$allowlist" '
    def contains_unknown: [.. | select(. == true)] | length > 0;

    (
      $allowlist
      | split("\n")
      | map(sub("#.*$"; "") | [splits("[[:space:]]+")] | map(select(. != "")))
      | map(select(length > 0))
      | map(
          if length == 2 then { address: .[0], attribute: .[1] }
          else error("vm-update-allowlist: expected ADDRESS ATTRIBUTE, got: \(join(" "))")
          end
        )
    ) as $allowed
    | .resource_changes[]?
    | select(
        .address == "proxmox_virtual_environment_vm.kite"
        or .address == "proxmox_virtual_environment_vm.magpie"
        or .address == "proxmox_virtual_environment_vm.heron"
        or .address == "proxmox_virtual_environment_vm.partridge"
      )
    | select(any(.change.actions[]; . == "update"))
    | .address as $address
    | (.change.before // {}) as $before
    | (.change.after // {}) as $after
    | (.change.after_unknown // {}) as $unknown
    | [
        ($before + $after + $unknown | keys[])
        | select($before[.] != $after[.] or ($unknown[.] | contains_unknown))
      ] as $changed
    | (
        $changed
        - ["reboot_after_update"]
        - [$allowed[] | select(.address == $address) | .attribute]
      ) as $refused
    | if ($changed | length) == 0 then
        "\($address): update with no changed attribute found (cannot be allowed by name; read the plan)"
      elif ($refused | length) > 0 then
        "\($address): \($refused | join(", "))"
      else
        empty
      end
  ' "$plan_json")"

if [[ -n "$unsafe_updates" ]]; then
  echo "refusing Terraform plan that changes a protected VM in place:" >&2
  printf '%s\n' "$unsafe_updates" >&2
  echo "allow an intended change in terraform/vm-update-allowlist" >&2
  exit 1
fi
