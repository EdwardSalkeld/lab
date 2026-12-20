## Lab Terraform Notes

This Terraform root manages VMs on Proxmox.

Active resources:

- `proxmox_virtual_environment_vm.partridge`
- `proxmox_virtual_environment_vm.magpie`
- `proxmox_virtual_environment_vm.kite`
- `proxmox_virtual_environment_vm.heron` ([installer stage](../docs/heron.md))

## State And Running Terraform

State is one object, `lab/terraform.tfstate`, in the Cloudflare R2 bucket
`infrastructure`, reached through Terraform's `s3` backend. A lock object
beside it stops two runs writing at once. The bucket's endpoint and access key
are not in this repository; fourth reads them from
`/var/lib/deploy/creds/lab.env` as `AWS_ENDPOINT_URL_S3`, `AWS_ACCESS_KEY_ID`
and `AWS_SECRET_ACCESS_KEY`, next to the Proxmox variables.

Terraform runs on fourth: a plan for each pull request that touches this
directory, and an apply on each merge to `main` that touches it. To see what a change would do,
open a pull request and read its `terraform-plan` check.

[imports.tf](imports.tf) names the Proxmox ID of each installed VM. Record Heron there after creation. If the state is ever
lost, the next apply rebuilds it from those blocks, so the bucket holds nothing
that cannot be recovered.

An apply that is killed part-way can leave `lab/terraform.tfstate.tflock` in
the bucket, and later applies then fail with "Error acquiring the state lock".
After checking that no Terraform job is running on fourth, delete that object
in the Cloudflare R2 dashboard and re-run the deploy.

The NixOS installer ISO that `partridge` keeps attached,
`local:iso/nixos-26.05-minimal-x86_64-linux.iso` on `sol`, is not managed here.

There is no standing disposable Debian cloud-image VM on `main`. When the next
remote-only bootstrap exercise starts, add its Terraform resources in a branch
and use [../docs/wren-playbook.md](../docs/wren-playbook.md) as the reference
pattern.

## Plan Guard

The deploy applies Terraform unattended when a merge to `main` touches it, so
`deploy/assert-safe-terraform-plan.sh` checks each plan first, on pull requests
and before the apply. For the three VMs it refuses:

- any create, delete, replace or forget;
- any in-place update, unless every changed top-level attribute is either
  `reboot_after_update` or listed for that VM in
  [vm-update-allowlist](vm-update-allowlist).

`reboot_after_update` is always allowed because it only tells the provider how
to apply later changes and sends nothing to Proxmox. Everything else is refused
by default because a VM attached to the wrong resource address, for example by
an import with the wrong ID, shows up as an in-place update that would rename
or resize it.

To change a VM in place, add a line such as
`proxmox_virtual_environment_vm.magpie memory` to the allowlist in the same pull
request, check in the pull request's plan that the change is the intended one,
and remove the line once it has been applied. A refused plan names the
attributes that need allowing.

`scripts/check-terraform-plan-guard.sh` tests the guard and runs in CI.

## Repo-Managed VM

- Name: `partridge`
- Node: `sol`
- Root disk: 24 GiB on `local-lvm`
- Code disk: 5 GiB on `local-lvm`
- Postgres disk: 5 GiB on `local-lvm`
- Vaultwarden disk: 2 GiB on `local-lvm`
- Prometheus disk: 10 GiB on `local-lvm`
- Loki disk: 10 GiB on `local-lvm`
- Network bridge: `vmbr0`

`partridge` is managed by the root Nix flake as `.#partridge`.
`reboot_after_update = false` keeps an in-place Terraform change from
rebooting it, since it runs the database, git hosting and the password vault.

## Chatting Host

- Name: `magpie`
- Node: `sol`
- Root disk: 36 GiB on `local-lvm`
- Workspace disk: 15 GiB on `local-lvm`
- Docker/CI disk: 30 GiB on `local-lvm`
- Network bridge: `vmbr0`

`magpie` is managed by the root Nix flake as `.#magpie`. It runs `chatting`
and the Forgejo Actions runner. The workspace disk (`scsi1`, serial
`magpie-workspace`) is mounted at `/srv/chatting/workspace`, and the Docker/CI
disk (`scsi2`, serial `magpie-ci`, ext4 labelled `dockerdata`) at
`/var/lib/docker`, so neither fills the root filesystem. `prevent_destroy`
guards the VM because it holds both data disks.

Terraform still leaves the Proxmox guest-agent option off for `magpie`: the
resource has no `agent` block and sets `reboot_after_update = false`. Both
date from when `magpie` was an ISO-booted installer VM, where an enabled agent
made Proxmox/Terraform wait on guest-agent reboot commands that could not
succeed. `magpie` now has a real NixOS install running `qemu-guest-agent`
(`nixos/modules/proxmox-guest.nix`), so the option can be enabled like on
`partridge` and `kite`; that has not been done yet.

### Growing Magpie's workspace disk

The plan guard refuses a disk change unless the pull request adds
`proxmox_virtual_environment_vm.magpie disk` to `vm-update-allowlist`; the
same goes for the root disk below.

The 15 GiB default increases `scsi1` from 5 GiB by 10 GiB. The filesystem had
only 164 MiB available on 2026-10-25. Check whether `lab.env` on fourth
overrides `magpie_workspace_disk_size`, and review the Terraform
plan for an in-place disk expansion. Sol's 141.23 GiB thin pool was 49.02%
used on that date (about 72 GiB physically free); recheck before applying.

The workspace is ext4 on the whole disk labelled `workspace`, with serial
`magpie-workspace`. `/srv/chatting/workspaces` is a bind mount of its
`workspaces` directory, so growing this one filesystem fixes both alerts.
No partition growth is required. Terraform grows the virtual disk; NixOS
`autoResize` enables filesystem growth on a subsequent mount. To make the
extra space usable immediately after Terraform applies, verify the enlarged
disk and run the online ext4 resize on Magpie:

```sh
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS,SERIAL
findmnt -n -o SOURCE /srv/chatting/workspace
sudo resize2fs /dev/disk/by-label/workspace
df -h /srv/chatting/workspace /srv/chatting/workspaces
```

An already-active filesystem growth service may not rerun on a NixOS switch.
The online command above avoids needing a reboot or unmount. Check that the
chatting handler and worker remain active after resizing.

### Growing Magpie's root disk

The 36 GiB default increases the existing 24 GiB disk by 12 GiB. Check that
`lab.env` on fourth does not override `magpie_root_disk_size`,
and review the Terraform plan for an in-place `scsi0` size change before
applying it. Sol's `local-lvm` thin pool had approximately 86 GiB physically
free when checked on 2026-10-13; check current capacity before applying.

Terraform only enlarges the virtual disk. Magpie's NixOS configuration enables
`boot.growPartition` and `fileSystems."/".autoResize` so the final root partition
and its ext4 filesystem consume additional space on the next boot after that
configuration is deployed. An immediate online resize can instead be done with
`growpart` followed by `resize2fs`; a NixOS switch alone does not guarantee that
an already-active growth service will run again after a disk expansion.

The current guest root is the final partition on the disk with serial
`magpie-root`: `/dev/sdb2`, labelled `nixos`, following the EFI partition.
Resolve the current root device and confirm the parent disk's serial before
resizing: device names can change. For the layout verified on 2026-10-14:

```sh
findmnt -n -o SOURCE /
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS,SERIAL
sudo sfdisk --dump /dev/sdb > magpie-root-before-grow.sfdisk
growpart_path="$(nix build --no-link --print-out-paths nixpkgs#cloud-utils.guest)/bin/growpart"
sudo "$growpart_path" --dry-run /dev/sdb 2
sudo "$growpart_path" --update=on /dev/sdb 2
sudo resize2fs /dev/sdb2
```

The online resize completed on 2026-10-14 without a reboot. The root partition
grew from 23.5 to 35.5 GiB while retaining its start sector and UUID; ext4 now
reports 35 GiB usable, about 15 GiB available and 57% used. All three chatting
services remained active and no systemd units were failed. A partition-table
backup is stored on Magpie at `/root/magpie-root-before-grow-20261014.sfdisk`.

After any guest resize, verify the disk is 36 GiB,
the root filesystem is roughly 35.5 GiB, and chatting is healthy:

```sh
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS,SERIAL
df -h /
systemctl --failed
systemctl is-active chatting-bbmb.service chatting-handler.service chatting-worker.service
```

The host disk can also be enlarged directly on Sol with
`qm disk resize 75280 scsi0 36G`. This does not resize the guest filesystem
or require a guest reboot. Keep Terraform's desired size aligned with the
host to avoid drift. Guest resize requires privileged access; the completed
online resize used Edward's passwordless sudo access.

## Kite VM

`kite` is a NixOS VM for Jellyfin, Navidrome, MPD, Photoview and MCM on
`luna`, the second, standalone Proxmox host. Terraform reaches luna through
its own Proxmox API, so `LUNA_PROXMOXENDPOINT` and `LUNA_PROXMOXTOKEN` must be
set for any plan or apply that touches `kite`. The VM shape is:

- root disk: 24 GiB
- Jellyfin metadata/cache disk: 32 GiB
- Navidrome metadata/cache disk: 8 GiB
- MCM app-state disk: 8 GiB
- CPU: 4 cores
- memory: 8192 MiB
- exposed service ports in the NixOS config: 4533, 8000, 8096

The guest config is exposed as `.#kite`. Its external multi-TB media disks
(`scsi4`, `scsi5`) and the USB DAC are attached on luna by hand, because
Proxmox allows raw host devices only for `root@pam`, not Terraform's API token.
`ignore_changes = [disk, usb]` keeps plans from detaching them, and
`prevent_destroy` guards the VM. [../docs/luna-proxmox-plan.md](../docs/luna-proxmox-plan.md)
records how luna and kite were set up.

## Disposable Debian VM Reference

The `wren` exercise established the current reference pattern for a disposable
remote-only Debian cloud-image VM:

- use Proxmox native cloud-init rather than snippet uploads
- keep the guest on DHCP
- use a minimal boot shape: imported `virtio0` root disk plus serial console
- treat boot-shape changes as replacement-only
- do direct guest SSH debugging once the machine is reachable

That flow is documented in [../docs/wren-playbook.md](../docs/wren-playbook.md)
and should be reapplied in a fresh branch when the next disposable VM is
introduced.
