#!/usr/bin/env bash
# Check deploy/assert-safe-terraform-plan.sh against fixture plans, that it
# protects every Proxmox VM declared in terraform/, and that
# terraform/vm-update-allowlist only names those VMs.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
guard="$repo_root/deploy/assert-safe-terraform-plan.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

# A VM as the provider reports it, trimmed to a few attributes of each shape.
vm='{
  name: "example",
  reboot_after_update: true,
  ipv4_addresses: [["127.0.0.1"]],
  memory: [{ dedicated: 4096 }],
  disk: [{ interface: "scsi0", size: 24 }]
}'

plan() {
  local address="$1" actions="$2" after="${3:-.}" unknown="${4:-{\}}"
  jq -n --arg address "$address" --argjson actions "$actions" "
    $vm as \$before
    | {
        format_version: \"1.2\",
        resource_changes: [
          {
            address: \"proxmox_virtual_environment_file.unprotected\",
            change: { actions: [\"delete\", \"create\"] }
          },
          {
            address: \$address,
            change: {
              actions: \$actions,
              before: \$before,
              after: (\$before | $after),
              after_unknown: $unknown
            }
          }
        ]
      }
  " > "$work/plan.json"
}

# expect WANT ADDRESS ACTIONS [AFTER [AFTER_UNKNOWN]]: AFTER is a jq filter
# that turns the VM before the change into the VM after it. The guard reads
# $work/allowlist, which each caller sets up first.
expect() {
  local want="$1" address="$2" actions="$3" rc=0
  plan "${@:2}"
  "$guard" "$work/plan.json" "$work/allowlist" > /dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    fail "${*:2} with allowlist '$(tr '\n' ';' < "$work/allowlist")' exited $rc, expected $want"
  fi
}

allow() {
  printf '%s\n' "$@" > "$work/allowlist"
}

# Every VM resource, with [0] for the ones that use count, as plan JSON
# addresses them.
mapfile -t addresses < <(
  awk '
    /^resource "proxmox_virtual_environment_vm" "/ {
      split($0, parts, "\"")
      address = "proxmox_virtual_environment_vm." parts[4]
      counted = 0
      next
    }
    address != "" && /^  (count|for_each) *=/ { counted = 1 }
    address != "" && /^}/ {
      print address (counted ? "[0]" : "")
      address = ""
    }
  ' "$repo_root"/terraform/*.tf | sort
)

if [[ "${#addresses[@]}" -eq 0 ]]; then
  fail "found no proxmox_virtual_environment_vm resources in terraform/"
fi

for address in "${addresses[@]}"; do
  allow ''

  if ! grep -qF "\"$address\"" "$guard"; then
    fail "$address is not protected by $(basename "$guard")"
  fi

  expect 1 "$address" '["delete","create"]'
  expect 1 "$address" '["create","delete"]'
  if [[ "$address" == "proxmox_virtual_environment_vm.heron" ]]; then
    expect 0 "$address" '["create"]'
  else
    expect 1 "$address" '["create"]'
  fi
  expect 1 "$address" '["delete"]'
  expect 1 "$address" '["forget"]'
  expect 0 "$address" '["no-op"]'
  expect 0 "$address" '["read"]'

  rename='.name = "other"'
  resize='.disk[0].size = 48'
  no_reboot='.reboot_after_update = false'

  allow ''
  expect 0 "$address" '["update"]' "$no_reboot"
  expect 1 "$address" '["update"]' "$rename"
  expect 1 "$address" '["update"]' "$resize"
  expect 1 "$address" '["update"]' "$no_reboot | $rename"
  expect 1 "$address" '["update"]' 'del(.memory)'
  expect 1 "$address" '["update"]' '.usb = []'
  # Values only known after the apply count as changes, at any depth.
  expect 1 "$address" '["update"]' 'del(.ipv4_addresses)' '{ ipv4_addresses: true }'
  expect 1 "$address" '["update"]' "$no_reboot" '{ disk: [{ path_in_datastore: true }] }'
  expect 0 "$address" '["update"]' "$no_reboot" '{ disk: [{}], memory: [{}] }'
  # An update the guard cannot explain is refused rather than waved through.
  expect 1 "$address" '["update"]'

  allow "# intended" "$address disk  # grow the root disk" ""
  expect 0 "$address" '["update"]' "$resize"
  expect 0 "$address" '["update"]' "$no_reboot | $resize"
  expect 1 "$address" '["update"]' "$rename"
  expect 1 "$address" '["update"]' "$resize | $rename"
  expect 1 "$address" '["delete","create"]' "$resize"

  allow "proxmox_virtual_environment_vm.unrelated disk"
  expect 1 "$address" '["update"]' "$resize"

  # A malformed allowlist refuses every plan with an update, whatever it changes.
  for line in "$address" "$address disk name"; do
    allow "$line"
    plan "$address" '["update"]' "$no_reboot"
    if "$guard" "$work/plan.json" "$work/allowlist" > /dev/null 2>&1; then
      fail "malformed allowlist line '$line' was accepted"
    fi
  done
done

# Resources the guard does not protect may still be replaced or updated.
allow ''
expect 0 proxmox_virtual_environment_file.example '["delete","create"]'
expect 0 proxmox_virtual_environment_file.example '["update"]' '.name = "other"'

echo '{"format_version":"1.2"}' > "$work/plan.json"
"$guard" "$work/plan.json" "$work/allowlist" > /dev/null 2>&1 || fail "plan with no resource_changes was refused"

plan "${addresses[0]}" '["update"]' '.reboot_after_update = false'
if "$guard" "$work/plan.json" "$work/missing" > /dev/null 2>&1; then
  fail "a missing allowlist was not refused"
fi

# Without an allowlist argument the guard reads the one in the repository,
# which must parse and must not go stale by naming a VM that no longer exists.
"$guard" "$work/plan.json" > /dev/null 2>&1 || fail "the guard refused with terraform/vm-update-allowlist"
while read -r address _; do
  if [[ ! " ${addresses[*]} " == *" $address "* ]]; then
    fail "terraform/vm-update-allowlist names $address, which is not a VM in terraform/"
  fi
done < <(sed 's/#.*//' "$repo_root/terraform/vm-update-allowlist" | awk 'NF')

if [[ "$failures" -ne 0 ]]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi

echo "PASS: plan guard enforces bootstrap and update rules on ${addresses[*]}"
