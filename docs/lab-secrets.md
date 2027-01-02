# Lab secrets

Hosts receive their secrets as files that fourth pushes over SSH from the
secrets store; the repo holds no secret values, encrypted or not. The host side is
[`nixos/modules/lab-secrets.nix`](../nixos/modules/lab-secrets.nix), in every
host's configuration. A host declares only names: which files it wants, which
variables each holds and which secret in the store each variable comes from.
Values never pass through Nix, the Nix store or this repo.

The module writes the host's declarations (names only) to
`/etc/lab-secrets/spec.json`, so every built system carries them at
`<system>/etc/lab-secrets/spec.json`. On a host that declares no files and no
keys, the module only adds that empty spec, creates an empty
`/var/lib/lab-secrets` and installs the receiver.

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

A secret that spans lines, such as a private key, gets a file of its own.
`content` names its secret in the store, and the file holds the value as it
is:

```nix
alcachofa.labSecrets.files."app-ssh-key" = {
  content = "app_ssh_key";
  owner = "app";
};
```

- The file name matches `^[a-z0-9][a-z0-9.-]*$` and is written to
  `/var/lib/lab-secrets/<name>`; `path` gives that for consumers.
- A file sets exactly one of `env` and `content`.
- `env` maps each variable (`^[A-Z_][A-Z0-9_]*$`) to the name of its secret in
  the store (`^[a-z][a-z0-9_]*$`).
- `content` is the name of one secret in the store (`^[a-z][a-z0-9_]*$`).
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

A `content` file holds its value exactly, plus a final newline if the value
lacks one: the store usually drops it, and OpenSSH will not read a private
key without it. The value may span lines but must not contain a carriage
return or NUL, or be only whitespace.

A `content` file can also hold a whole env file, so a service with many
settings has one entry in the store rather than one per variable. The receiver
does not check the lines of a `content` file, so a value in it follows
systemd's own quoting rules and may be quoted.

## The manifest

[`nixos/secrets-manifest.json`](../nixos/secrets-manifest.json) lists, for
every host in the flake, the files it declares and each file's variables and
store keys (`env`), or its one store key (`content`). fourth reads it to decide which secrets to send to which host: from
the deployed commit during a deploy, and from the head of `main` otherwise. It
is generated from the flake output `labSecretsManifest`:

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

fourth runs `/opt/lab-secrets/push` as its `secrets` user, the only user on
fourth that can read the secrets store. That script lives on fourth, not in
this repo. It connects with one of two commands and writes the bundle to
stdin:

- `lab-secrets-receive`: the receiver uses the spec of the running system,
  `/run/current-system/etc/lab-secrets/spec.json`.
- `lab-secrets-receive <system>`: the receiver uses
  `<system>/etc/lab-secrets/spec.json`. `<system>` must match
  `^/nix/store/[a-z0-9]{32}-nixos-system-<host>-[A-Za-z0-9.+_-]+$` for this
  host's name, and must be the running system, the system profile or the
  system that the last `lab-fetch` rooted at
  `/nix/var/nix/gcroots/lab-fetch-system`.

Either way the spec comes from a Nix-built system already on the host, never
from fourth or the bundle. The spec decides which variables reach which service as
which user; a caller who could choose them could, for example, set
`LD_PRELOAD` for a root service. A name in `/nix/store` alone does not show
that: any local user can add a store path with a matching name. Only a switch,
or a `lab-fetch` that has checked the path is what a commit of this repo
builds, puts a system on that list.

The bundle:

```json
{"files": {"app.env": {"API_TOKEN": "...", "DB_PASSWORD": "..."}, "app-ssh-key": "..."}}
```

The bundle names every file the spec declares, each with exactly its declared
variables or, for a `content` file, its value as a string, so a file is always
written whole.

fourth pushes in three ways:

- **Deploy.** [`deploy/nix-switch.sh`](../deploy/nix-switch.sh) reads the
  manifest at the deployed commit. For each host that declares at least one
  file, it sends `lab-fetch` over the deploy key (the same checks and fetch as
  `lab-switch`, without switching), so the new system is on the host. It then
  runs `sudo -n -u secrets /opt/lab-secrets/push --sha <commit> --target
  <host>=<system> ...`, which pushes with `lab-secrets-receive <system>`.
  The fetch roots the system, so garbage collection cannot remove it before
  the push. The root stays until the next fetch replaces it.
  The switches follow. A failed fetch or push makes the deploy fail but does
  not stop the switches; a host whose fetch failed gets no push. If no host
  declares a file, or the commit has no manifest, the deploy skips both steps.
  If the push command is missing or sudo refuses it, the deploy says so and
  switches without pushing.
- **Timer.** fourth runs `/opt/lab-secrets/push` with no arguments on a
  schedule. It reads the manifest from `main` and pushes every host in it
  with `lab-secrets-receive`. A host that declares no files gets an empty
  bundle, so a file it no longer declares is still removed. A host whose running system
  declares different files or variables from `main` (after a merge that is
  not yet deployed, or after a switch that rolled back) rejects the whole
  bundle and gets nothing until the two agree. The rejection names the spec
  it checked.
  The timer reads the store on every run but only sends a host its bundle
  when it differs from the one the timer last delivered there. It also sends
  after that host's last push failed, after a deploy has pushed it, and once a
  day, so a file changed by hand on a host is put right within a day.
- **By hand.** The `push-secrets` workflow asks fourth to run
  [`deploy/push-secrets.sh`](../deploy/push-secrets.sh), which does the same
  as the timer, so it skips hosts whose bundle has not changed. Use it after
  changing a value in the store:

  ```sh
  gh workflow run push-secrets.yml --repo EdwardSalkeld/lab
  ```

Pushing for the new system before the switch has two consequences:

- The owner and group of each file must exist on the running system. A file
  owned by a user that the new system creates is rejected, along with the rest
  of that host's bundle, until the host runs the new system. Add the user in
  one deploy and the file in a later one, or push again after the deploy.
- A file both systems declare is rewritten before the switch with the
  variables the new system declares. If the switch rolls back, the old system
  reads that version until a push that matches the running system.

A push for a named system removes no files, so a rolled-back switch still
finds every file the old system declares. Files no system uses any more are
removed by the next push without a system path, which waits until the
running system matches `main`. Removing them on activation instead would
take them away from a switch that then rolls back.

A host that runs a system from before `lab-fetch` and the receiver existed
refuses `lab-fetch` and has no secrets key. Deploy the module to every host
before any host declares a file, or that deploy reports failure.

`content` files need the same care. A receiver from before them rejects a
spec that declares one, and so does a push on fourth from before them. Install
the current push on fourth and deploy the receiver to a host before that host
declares a `content` file. Otherwise the deploy that adds it reports failure,
and the host gets none of its files until a push after the switch.

The receiver restarts units before it exits, so slow restarts count towards
fourth's SSH timeout for that host.

## What the receiver guarantees

The receiver is
[`tools/lab-secrets/receive.py`](../tools/lab-secrets/receive.py). The forced
command passes it the host's name.

- It runs only for `lab-secrets-receive` with no argument or one system path
  that matches the pattern above for this host, and exits 2 otherwise.
- It exits 1 and writes nothing if that system is not on the host, is not the
  running, profile or last fetched system, has no spec, or has a spec that
  does not resolve to a file inside `/nix/store`. The running system's spec is
  held to the same store rule.
- It reads at most 1 MiB. It checks the whole bundle before writing anything:
  valid UTF-8 JSON with no repeated keys, exactly the declared files, exactly
  the declared variables in each env file, every variable's value a string
  with no newline, carriage return, NUL, backslash or quote and no leading or
  trailing whitespace, every `content` file's value a string with no carriage
  return or NUL that is not only whitespace, and every owner and group present
  on the host. Any failure
  exits 1 and writes nothing.
- It holds an exclusive lock on `/var/lib/lab-secrets` while it writes, so
  two pushes to the same host run one after the other.
- A file is replaced only when its contents, owner, group or mode differ. It
  is written to a temporary file in the same directory (created `0600`, then
  given its owner, group and mode, and synced), then renamed over the old one,
  so a consumer never sees a partial file. A symlink at the file's name is
  replaced, not followed.
- On a push with no system path, regular files in `/var/lib/lab-secrets`
  that the running system does not declare are removed, so a retired secret
  does not linger. A push for a named system removes nothing. Symlinks and
  directories there are left alone.
- The `restartUnits` of every changed file are try-restarted, each unit once.
  When staging files for a different system, a unit that systemd reports as
  missing is left for the switch to load.
  A failed restart is reported and the rest still run; the exit status is
  then 1. The next push finds the file unchanged and restarts nothing, so a
  failed restart has to be redone by hand.
- It prints `<file>: changed` or `<file>: unchanged` for each file, then any
  removed files and restarted units. A rejection also names the spec it
  checked. It never prints a value or a name taken from the bundle that the
  host did not declare, including when it fails.

## The store export

The store is the only place that holds every value, so fourth also exports it
each night. It lists every secret the machine account can read, encrypts the
list with age before it leaves fourth, to Ed's SSH key on each Mac, and sends
the result to Kite as the `lab-secrets-export` user. That user's only command is
[`tools/lab-secrets/store_export.py`](../tools/lab-secrets/store_export.py),
from [`nixos/hosts/kite/lab-secrets-export.nix`](../nixos/hosts/kite/lab-secrets-export.nix),
and it accepts only fourth's secrets key.

- Exports are kept in `/data/full/lab-secrets-export` on Kite as
  `lab-secrets-<UTC date>.age`. A second export on the same day replaces the
  first, and the newest 60 are kept. Being under `/data/full`, they also go
  off-site with Kite's restic backup and to fourth's local copy of the disk.
- fourth sends a line with the export's length and SHA-256, then the export.
  The writer saves it only if exactly that many bytes arrive and match, so an
  upload cut off partway cannot replace that day's good export. It also
  refuses anything that is not a binary age file or is over 8 MiB, and writes
  nothing then. It prints the file name and size only.
- An export decrypts to the JSON that `bws secret list` prints: one object per
  secret, with its `key`, `value` and `note`.

To read one on either Mac, with that Mac's SSH key:

```sh
age -d -i ~/.ssh/id_ed25519 lab-secrets-2026-12-22.age | jq -r '.[].key'
```

Run the receiver's and writer's tests with:

```sh
python3 -I -B -m unittest discover -s tools/lab-secrets
```
