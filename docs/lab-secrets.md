# Lab secrets

Hosts can receive secrets as env files that fourth pushes over SSH, instead of
decrypting them from the repo. The host side is
[`nixos/modules/lab-secrets.nix`](../nixos/modules/lab-secrets.nix), in every
host's configuration. A host declares only names: which files it wants, which
variables each holds and which secret in the store each variable comes from.
Values never pass through Nix, the Nix store or this repo.

On a host that declares no files and no keys, the module only creates an
empty `/var/lib/lab-secrets` and installs the receiver.

## Declaring a file

```nix
alcachofa.labSecrets.files."app.env" = {
  env = {
    API_TOKEN = "app_api_token";
    DB_PASSWORD = "app_db_password";
  };
  owner = "app"; # default root
  group = "app"; # default root
  mode = "0440"; # default 0400
  restartUnits = [ "app.service" ];
};

systemd.services.app.serviceConfig.EnvironmentFile =
  config.alcachofa.labSecrets.files."app.env".path;
```

- The file name matches `^[a-z0-9][a-z0-9.-]*$` and is written to
  `/var/lib/lab-secrets/<name>`; `path` gives that for consumers.
- `env` maps each variable (`^[A-Z_][A-Z0-9_]*$`) to the name of its secret in
  the store (`^[a-z][a-z0-9_]*$`). It must not be empty.
- `mode` matches `^0[0-7]{3}$`.
- `restartUnits` are try-restarted when the file's contents, owner, group or
  mode change; a unit that is not running stays stopped.

Evaluation fails with an assertion if any of these do not hold. The owner and
group must also exist on the host, but only the receiver checks that, when a
bundle arrives: a missing one makes it reject every bundle.

The directory is `0711` and owned by root, so a service can open its own file
by path but nobody other than root can list the directory. A file exists only
after fourth's first push to the host, so a unit that must start before then
needs to tolerate it missing (for example `EnvironmentFile=-...`).

Each file holds one `VAR=value` line per variable, sorted by variable name,
with the value unquoted and exactly as received. systemd's `EnvironmentFile=`
gives quotes, backslashes and leading or trailing whitespace a meaning of
their own, so the receiver rejects values that contain them.

## The manifest

[`nixos/secrets-manifest.json`](../nixos/secrets-manifest.json) lists, for
every host in the flake, the files it declares and each file's variables and
store keys. fourth reads it from its checkout of `main` to decide which secrets
to send to which host. It is generated from the flake output
`labSecretsManifest`:

```sh
scripts/update-secrets-manifest.sh
```

The flake check `secrets-manifest` fails while the checked-in copy differs from
what the hosts declare, so a change that adds, removes or renames a secret
must update the manifest in the same commit.

## Pushing to a host

`alcachofa.labSecrets.authorizedKeys` gives root keys whose forced command runs
only the receiver. It is a separate key from fourth's deploy key in
[`remote-deploy.nix`](../nixos/modules/remote-deploy.nix): the deploy key
cannot push secrets and the secrets key cannot switch the system.

fourth runs `ssh root@<host> lab-secrets-receive` and writes the bundle to
stdin:

```json
{"files": {"app.env": {"API_TOKEN": "...", "DB_PASSWORD": "..."}}}
```

The bundle names every file the host declares, each with exactly its declared
variables, so a file is always written whole.

## What the receiver guarantees

The receiver is
[`tools/lab-secrets/receive.py`](../tools/lab-secrets/receive.py). The host's
declarations are built into it as JSON (names only).

- It runs only for the command `lab-secrets-receive` and exits 2 otherwise.
- It reads at most 1 MiB. It checks the whole bundle before writing anything:
  valid UTF-8 JSON with no repeated keys, exactly the declared files, exactly
  the declared variables in each, every value a string with no newline,
  carriage return, NUL, backslash or quote and no leading or trailing
  whitespace, and every owner and group present on the host. Any failure
  exits 1 and writes nothing.
- It holds an exclusive lock on `/var/lib/lab-secrets` while it writes, so
  two pushes to the same host run one after the other.
- A file is replaced only when its contents, owner, group or mode differ. It
  is written to a temporary file in the same directory (created `0600`, then
  given its owner, group and mode, and synced), then renamed over the old one,
  so a consumer never sees a partial file. A symlink at the file's name is
  replaced, not followed.
- Regular files in `/var/lib/lab-secrets` that are not declared are removed,
  so a retired secret does not linger. Symlinks and directories there are left
  alone.
- The `restartUnits` of every changed file are try-restarted, each unit once.
  A failed restart is reported and the rest still run; the exit status is
  then 1. The next push finds the file unchanged and restarts nothing, so a
  failed restart has to be redone by hand.
- It prints `<file>: changed` or `<file>: unchanged` for each file, then any
  removed files and restarted units. It never prints a value or a name taken
  from the bundle that the host did not declare, including when it fails.

Run the receiver's tests with:

```sh
python3 -I -B -m unittest discover -s tools/lab-secrets
```
