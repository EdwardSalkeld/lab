# Spend ledger on Partridge

The ledger runs on Partridge behind the HTTPS reverse proxy at
`https://spend-ledger.alcachofa.faith/`. The proxy permits the home LAN and
tailnet. The API listens only on loopback; PostgreSQL uses peer authentication
over its local socket. The `spend_ledger` database is included in Partridge's
existing PostgreSQL backup job.

The name is a public alias of `partridge.ts.alcachofa.faith`, managed outside
this repository, so it resolves to Partridge's tailnet address. The proxy adds
the name to Partridge's DNS-validated ACME certificate.

On first start a root-only environment file is generated on Partridge. The UI
username is `edward`; an administrator can retrieve the password over a secure
shell with:

```sh
sudo sed -n 's/^LEDGER_UI_PASSWORD=//p' /var/lib/spend-ledger-secrets/credentials.env
```

The ingestion token is stored separately. Partridge reads it from the secrets
store's `partridge_ledger_ingest_token`; the Chatting handler on Magpie reads
it from `CHATTING_LEDGER_INGEST_TOKEN` in the store's
`magpie_chatting_handler_env`. The two must hold the same value.

A separate agent token lets the handler merge, correct and void entries when an
agent settles a possible duplicate. It is not stored: both services derive it
from the ingestion token when they start, using
[`ledger-agent-token.nix`](../nixos/modules/ledger-agent-token.nix). Rotating
the ingestion token therefore rotates both.

The ingestion token in
the local credentials file is a fallback and is overridden by
`/var/lib/lab-secrets/spend-ledger-ingest.env`. Do not paste
credentials into chat or source control. Back up the local credentials file
securely if the browser password needs to survive a host rebuild; if it is lost,
a new browser password is generated. Chatting's ledger notification destination
is configured independently in the personal inbox configuration.

The service runs database migrations at startup and restarts on failure. Check
`systemctl status spend-ledger` and `journalctl -u spend-ledger` if it fails to
start. To update the app, update its pinned revision in `flake.nix`, run
`nix flake lock`, and review the lock file change.
