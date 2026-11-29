# Spend ledger on Partridge

The ledger runs on Partridge behind the HTTPS reverse proxy at
`https://spend-ledger.int.alcachofa.faith/`. The proxy permits the home LAN and
tailnet. The API listens only on loopback; PostgreSQL uses peer authentication
over its local socket. The `spend_ledger` database is included in Partridge's
existing PostgreSQL backup job.

Before using the URL, arrange for `spend-ledger.int.alcachofa.faith` to resolve
to Partridge (for example, a local DNS alias to `partridge.int.alcachofa.faith`).
DNS for that name is managed outside this repository. The proxy adds the name
to Partridge's DNS-validated ACME certificate.

On first start a root-only environment file is generated on Partridge. The UI
username is `edward`; an administrator can retrieve the password over a secure
shell with:

```sh
sudo sed -n 's/^LEDGER_UI_PASSWORD=//p' /var/lib/spend-ledger-secrets/credentials.env
```

The ingestion token is stored separately in SOPS-encrypted
`nixos/hosts/magpie/secrets/chatting-ledger.json`, shared between Partridge and
the Chatting handler on Magpie. The token in the local credentials file is a
fallback and is overridden by the rendered SOPS environment file. Do not paste
credentials into chat or source control. Back up the local credentials file
securely if the browser password needs to survive a host rebuild; if it is lost,
a new browser password is generated. Chatting's ledger notification destination
is configured independently in the personal inbox configuration.

The service runs database migrations at startup and restarts on failure. Check
`systemctl status spend-ledger` and `journalctl -u spend-ledger` if it fails to
start. To update the app, update its pinned revision in `flake.nix`, run
`nix flake lock`, and review the lock file change.
