---
name: lab-deploy
description: Use for EdwardSalkeld/lab NixOS host changes, Proxmox capacity, deployment checks and T3 troubleshooting.
---

Read AGENTS.md and the target host module. In the Lab checkout run
`nixfmt --check` on changed Nix files and evaluate the target with
`nix eval --no-update-lock-file --raw .#nixosConfigurations.magpie.config.system.build.toplevel.drvPath`
(substitute the intended host). Evaluation does not prove the system builds.
Use CI for heavy builds. For host inventory changes run
`python3 scripts/check-host-lists.py`.

Lab Terraform runs on fourth. Inspect the PR's terraform-plan for unexpected
changes, replacements and disk identities. Keep the plan guard intact. Main
deploys automatically through fourth. Verify the deploy run and host health
separately from PR checks. Leave merging to Edward unless explicitly instructed.

For T3 read docs/t3.md. Compare the unauthenticated /api/auth/session response
on loopback port 3773 with HTTPS through nginx. Check LAN and tailnet DNS
separately. If only tailnet HTTPS fails across Magpie hosts, check for a
Tailscale Serve listener before changing certificates. Never log pairing links.
