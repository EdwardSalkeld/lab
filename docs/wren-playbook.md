# Disposable Debian VM Playbook

This is the reference playbook for recreating a disposable zero-touch Debian VM
from scratch after the July 2026 `wren` exercise.

Current `main` intentionally does not keep a disabled disposable VM resource.
When the next remote-only bootstrap exercise starts, add the VM definition and
its one-off automation in a dedicated branch, then follow this pattern.

## Success Criteria

At the end of a successful run:

- Terraform has created or replaced the disposable Proxmox VM
- `billy@<vm>` works either on the LAN IP or over Tailscale
- `tailscale status` shows the VM joined with the intended tag set
- nginx serves the expected hello page

## Preconditions

Before starting, make sure these are already true:

- Terraform's Proxmox and state credentials are in `lab.env` on fourth
- GitHub Actions secrets exist:
  - `TS_OAUTH_CLIENT_ID`
  - `TS_OAUTH_SECRET`
  - whatever deploy key the one-off bootstrap workflow uses
- The Tailscale OAuth client is allowed to advertise the tag set you plan to
  use. The safe default is `tag:ci`.

## Design Rules

These are the guardrails that keep this path from falling back into the same
failure modes:

- Use the Debian generic cloud image with Proxmox native cloud-init.
- Keep the disposable VM on DHCP.
- Keep boot shape close to the minimal Proxmox cloud-image example:
  SeaBIOS, imported `virtio0` root disk, serial console.
- Treat boot-shape changes as replace-only, not in-place mutation.
- Do not depend on Proxmox snippet uploads or Proxmox-host root SSH.
- Once the VM is reachable, prefer direct guest SSH debugging over more deploy
  indirection.

## Canonical Rebuild Flow

### 1. Start from current `main`

```sh
git fetch origin
git checkout main
git pull --ff-only
```

If you are making repo changes as part of the rebuild, branch from current
`main` first.

### 2. Add and confirm the disposable VM shape in Terraform

Add a dedicated Terraform file for the disposable VM before applying. The July
2026 reference implementation used `terraform/hello-vm.tf` and `terraform/locals.tf`.
Before applying, confirm the new definition still has these properties:

- a dedicated `proxmox_virtual_environment_vm` resource for the disposable VM
- DHCP in `initialization.ip_config.ipv4.address = "dhcp"`
- `billy` user keys from `billy_public_ssh_keys` and `public_ssh_keys`
- imported root disk on `virtio0`
- serial console via `serial_device {}` and `vga { type = "serial0" }`
- lifecycle replacement driven by a dedicated replacement-signature resource or
  equivalent explicit recreate mechanism

If Terraform is about to migrate the root disk controller or boot profile
in place, stop and make it a replacement instead.

### 3. Apply Terraform

Open a pull request with the VM's resources, read the plan in its
`terraform-plan` check, and merge to apply it on fourth.

Expected outcome:

- the old disposable VM is destroyed and recreated when needed
- the new VM appears in Proxmox with the intended name
- cloud-init creates the `billy` account with the repo-managed SSH keys

### 4. Bootstrap the guest through the manual GitHub workflow

Add a one-off bootstrap workflow or equivalent remote entrypoint for the new VM.
The July 2026 `wren` reference used a `bootstrap wren direct` workflow with the
default input:

- `advertise_tags=tag:ci`

What this workflow does:

- joins the GitHub runner to the tailnet as `tag:ci`
- reaches whatever bootstrap entrypoint the branch introduces
- asks that entrypoint to find the target guest by LAN DNS first, then by
  trying Billy's SSH key directly against reachable `10.4.1.0/24` SSH
  responders
- installs nginx and Tailscale on the target guest
- clears any stale interactive Tailscale login state
- runs `tailscale up --client-id=... --client-secret=...`

This is the canonical zero-interaction join path. Do not fall back to a browser
auth URL unless the OAuth path itself is broken.

### 5. Verify the result directly

Verify from a shell with Billy's key:

```sh
ssh billy@<vm>.tailb35748.ts.net hostname
ssh billy@<vm>.tailb35748.ts.net systemctl is-active nginx tailscaled
curl http://<vm>.tailb35748.ts.net
```

Also verify locally on the box if needed:

```sh
tailscale status
hostname
systemctl is-active nginx tailscaled
cat /var/www/html/index.html
```

## Troubleshooting

### Terraform wants to mutate boot disks in place

Symptom:

- Proxmox rejects apply with errors around deleting `scsi0` or changing the boot
  disk/controller layout

Response:

- do not keep patching around the in-place mutation
- make the change replacement-only through a dedicated replacement-signature
  path or a one-time resource-address move if required

### The bootstrap workflow still behaves like old code

Symptom:

- the workflow keeps failing on an old DNS-only path or other stale behavior

Response:

- remember that the workflow will hit whatever live bootstrap entrypoint the
  branch chose, not just the repo copy
- if that entrypoint lives on an existing host, changing its Nix module in Git
  alone does nothing until that host has switched to the new repo state

### Tailscale rejects the requested tag

Symptom:

- `tailscale up` fails with `requested tags [...] are invalid or not permitted`

Response:

- use a tag the OAuth client is allowed to advertise
- the safe default for this path is `tag:ci`

### `tailscale up` is stuck in interactive login state

Symptom:

- `tailscale status` shows `NeedsLogin` after an earlier manual or interactive
  attempt

Response:

Clear the stale state before retrying:

```sh
pkill -f 'tailscale up' || true
tailscale logout || true
systemctl restart tailscaled
```

Then rerun the non-interactive OAuth join.

### The disposable VM never appears in DNS

Symptom:

- the expected hostnames do not resolve

Response:

- DNS is helpful but not required for this playbook
- the live bootstrap path should already fall back to discovering the guest by
  trying Billy's SSH key against reachable LAN SSH responders
- if the VM still cannot be found, debug whether the guest actually booted and
  requested DHCP rather than adding more DNS-first logic

## When To Debug Directly

Once Billy SSH access works to the guest, stop routing service bring-up through
extra deploy loops unless the point of the work is to improve the shared
automation itself.

For disposable guest bring-up, direct SSH is the shortest source of truth for:

- confirming cloud-init completion
- checking the real LAN IP
- inspecting `tailscaled` state
- verifying nginx content

## Files That Define This Path

Current `main` does not define this path. The exact Terraform file, workflow,
and remote entrypoint should be introduced by the branch that adds the next
disposable VM.
