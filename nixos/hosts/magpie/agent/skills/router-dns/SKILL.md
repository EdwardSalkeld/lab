---
name: router-dns
description: Use for LAN DNS overrides, DHCP reservations and public versus tailnet DNS in Edward's lab.
---

Consult Policy's estate/network.md. Check both DNS views before changing one.
Use `dig @10.4.1.1 NAME A` for the router. Public DNS lives in
brokensbone/webstack under dns/alcachofa_faith.py. A public CNAME pointing at
a tailnet device can be intentional.

For LAN overrides use edward/opnsense-terraform on code.alcachofa.faith
(SSH port 2222). In dns.tf prefer the existing DHCP reservation for the
address. Check the HTTPS virtual host with curl --resolve before rollout.
Run terraform fmt -check -recursive, terraform init -backend=false,
terraform validate and terraform test with the repo's mock provider.
Review the Forgejo plan for unrelated changes. Main applies to the router.
Never merge without explicit permission for that PR.
