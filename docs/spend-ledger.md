# Spend ledger on Partridge

The ledger runs on Partridge behind the HTTPS reverse proxy at
`https://spend-ledger.alcachofa.faith/`. The proxy permits the home LAN and
tailnet. The API listens only on loopback; PostgreSQL uses peer authentication
over its local socket. The `spend_ledger` database is included in Partridge's
existing PostgreSQL backup job.

The name is a public alias of `partridge.ts.alcachofa.faith`, managed outside
this repository, so it resolves to Partridge's tailnet address. The proxy adds
the name to Partridge's DNS-validated ACME certificate. The earlier name,
`spend-ledger.int.alcachofa.faith`, is still served while callers move, and
is the one a LAN client that is not on the tailnet has to use.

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
