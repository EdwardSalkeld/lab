# Heron bootstrap

Heron runs T3 independently on sol. The first merge should create only
`proxmox_virtual_environment_vm.heron` (4 vCPUs, 8 GiB RAM, 80 GiB root).
Check the plan, free capacity and installer ISO before merging. The initial
boot is the installer. CI builds the system but fourth does not target it yet.

1. Follow [the VM runbook](../nixos/install-vm-runbook.md) through step 5.
   Verify the selected disk has serial `heron-root` before partitioning.
2. From the installer as root, install the system at the reviewed merge commit.

   ```sh
   export NIX_CONFIG="experimental-features = nix-command flakes"
   system=$(nix build --no-link --print-out-paths "github:EdwardSalkeld/lab/$SHA#heron-bootstrap")
   nixos-install --system "$system" --no-root-passwd
   reboot
   ```

   Set SHA to the merge commit before running these commands. Disk precedes
   the ISO in boot order. Verify the installed OS, DHCP lease and SSH host key.
3. From an authorised workstation use `ssh -L 3773:127.0.0.1:3773 t3@<ip>`.
   In that shell run `codex login --device-auth`, then `t3 pair`. Open the
   local pairing URL on the workstation and keep the tunnel open. Treat the
   pairing URL as a secret. Check that a test turn runs as t3 in /home/t3.
   The VM has its own credentials, repositories and history.
4. Before further infrastructure changes, record the VM ID in Terraform
   imports and remove Heron's create exception from the plan guard and test.
   Eject the ISO and enable the guest agent in Terraform with a reviewed
   temporary update allowlist. Set up internal DNS and fourth's SSH trust.
   Move the bootstrap host into nixosConfigurations and remove its temporary
   package and check. Update the secrets manifest, switch and GC lists,
   GC wrapper and workflow choices together. Run scripts/check-host-lists.py.
