# Hybrid age keys for sops

The sops files under `nixos/hosts/*/secrets/` are encrypted to the recipients
in [`.sops.yaml`](../.sops.yaml): three personal keys (`edward_m1`,
`edward_mac`, `vault_backup`) plus the host that uses the file. This runbook
moves every recipient to a post-quantum hybrid age key (`age1pq1...`,
ML-KEM-768 + X25519) and gives every file a fresh data key. The secrets stay in
git, encrypted, so recovery works as before: check out the repo and decrypt
with a personal key.

## What each host has

[`nixos/modules/sops-hybrid-key.nix`](../nixos/modules/sops-hybrid-key.nix)
is in every host's configuration. On a host with sops secrets it:

- creates `/var/lib/sops-nix/key.txt` with `age-keygen -pq` during activation,
  before sops-nix decrypts anything. The directory is `0700` and the file
  `0600`, both owned by root. An existing key is never replaced.
- points `sops.age.keyFile` at that file and keeps `sops.age.sshKeyPaths` at
  its default, so sops-nix tries both the hybrid key and the key derived from
  `/etc/ssh/ssh_host_ed25519_key`. Files encrypted to either recipient decrypt.
- installs `age`, for reading the host's recipient.

Do not turn on `sops.age.generateKey`: it writes a classic X25519 key to the
same path, and the module's assertions refuse it.

The pinned sops-nix (its vendored sops 3.13.3 and age 1.3.1) reads hybrid
identities and recipients, so no flake input has to move for this.

## Requirements on the Mac

- sops 3.12 or later, and not 3.13.2 (it writes a wrong MAC for YAML lists
  with comments). The script checks this. 3.13.3 is known to work.
- age 1.3 or later for `age-keygen -pq`.
- The current personal key (`~/.ssh/id_ed25519`, or however sops finds it
  today) until every file has been re-keyed. If that SSH key has a
  passphrase, sops asks for it each time it opens a file with it: about two
  prompts per file in step 4, around 50 in all. sops does not use ssh-agent.

## 1. Deploy the host keys

Merge the module and let the normal deploy run. Each host makes its key on
that switch; nothing else changes, because every file is still encrypted to
the old recipients.

On each host, check the key and read its recipient:

```sh
sudo ls -l /var/lib/sops-nix/key.txt   # -rw------- root root
sudo age-keygen -y /var/lib/sops-nix/key.txt
```

The second command prints the host's public `age1pq1...` recipient (about
1,960 characters). It is not secret. The same line is in the switch output,
`journalctl -t lab-switch | grep 'Public key: age1pq1'`, on the switch that
created the key.

## 2. Make the personal keys

On each personal machine, make one hybrid key. Keep it somewhere private;
`age-keygen -o` refuses to overwrite an existing file.

```sh
umask 077
mkdir -p ~/.config/sops/age
age-keygen -pq -o ~/.config/sops/age/lab-pq.txt
age-keygen -y ~/.config/sops/age/lab-pq.txt
```

- `edward_mac` and `edward_m1`: one key on each Mac.
- `vault_backup`: make it on the Mac that runs step 4, at its own path so it
  does not collide with that Mac's personal key:

  ```sh
  umask 077
  age-keygen -pq -o ~/vault_backup-lab-pq.txt
  age-keygen -y ~/vault_backup-lab-pq.txt
  ```

  Store the key file in the vault. Delete the local copy once step 4 and the
  `--check` on the other Mac have passed.

For everyday use, have sops find the key: either
`export SOPS_AGE_KEY_FILE=~/.config/sops/age/lab-pq.txt` in the shell profile,
or append the file to sops' default key file
(`~/Library/Application Support/sops/age/keys.txt` on macOS, unless
`XDG_CONFIG_HOME` is set). A key file holds only identities and `#` comments;
any other line makes sops ignore the whole file.

## 3. Write the recipients file

Outside the repo, write one line per `.sops.yaml` anchor: the anchor name, a
space, the recipient. Lines starting with `#` are ignored.

```text
edward_m1 age1pq1...
edward_mac age1pq1...
vault_backup age1pq1...
partridge age1pq1...
magpie age1pq1...
kite age1pq1...
falcon age1pq1...
```

The script refuses to run unless every anchor ends up as an `age1pq1`
recipient. Leaving a classic recipient on a file would leave its data key
recoverable by a classical attack, whatever else it is encrypted to.

## 4. Re-key every file

On the Mac, from a branch of an up-to-date checkout:

```sh
scripts/sops-hybrid-rekey.sh \
  --recipients ~/lab-pq-recipients.txt \
  --identity ~/.config/sops/age/lab-pq.txt \
  --identity ~/vault_backup-lab-pq.txt
```

[`scripts/sops-hybrid-rekey.sh`](../scripts/sops-hybrid-rekey.sh):

1. checks that every sops file in the repo decrypts with the keys sops finds
   now, and stops before changing anything if one does not;
2. sets the anchors in `.sops.yaml` from the recipients file;
3. for each file, runs `sops updatekeys -y` (recipients from `.sops.yaml`)
   then `sops rotate -i` (a new data key, which is what removes access for
   the old keys);
4. checks that the file lists only `age1pq1` recipients that are in
   `.sops.yaml`, and that it decrypts with each `--identity` on its own, with
   no SSH key or default key file in reach.

It stops at the first file that fails. It never prints secret values. It is
safe to run again: leave out `--recipients` once `.sops.yaml` is updated, and
each run gives every file another fresh data key.

Then, on the other Mac, from the same branch:

```sh
scripts/sops-hybrid-rekey.sh --check --identity ~/.config/sops/age/lab-pq.txt
```

`--check` changes nothing; it only runs the checks in step 4.

Commit `.sops.yaml` and the re-keyed files together, open a pull request and
merge it.

## 5. Check the hosts

The deploy switches every host to the re-keyed files. A file that the host
cannot decrypt makes sops-nix fail and the switch fail, and the deploy then
rolls the host back to the previous generation (whose files still use the old
recipients). So a deploy that succeeds is the main check. On each host:

```sh
readlink /run/secrets                       # /run/secrets.d/<n>
sudo ls -ld --time-style=full-iso "$(readlink /run/secrets)"
journalctl -t lab-switch --since today | grep -i -E 'sops|secret'
```

The generation directory should date from the deploy and the journal should
show no sops-install-secrets errors. Since the files no longer list the
SSH-derived recipient, a host that installed them used its hybrid key.

## 6. Final stage

In a later pull request, once every host has deployed the re-keyed files:

- set `sops.age.sshKeyPaths = [ ];` in
  `nixos/modules/sops-hybrid-key.nix`, so sops-nix stops deriving an identity
  from the SSH host key;
- check that no `ssh-ed25519` or classic `age1` recipient is left in
  `.sops.yaml` or in any file (`git grep -n 'recipient: ssh-ed25519\|"recipient": "ssh-ed25519'`
  and `scripts/sops-hybrid-rekey.sh --check`);
- stop using the old personal SSH keys for sops.

## 7. Reissue the values

The re-key leaves every value the same. The repo is public, and the older,
classically encrypted copies of every file stay in git history, so anyone who
has saved them can recover today's values once a classical attack is
practical. Until a value is reissued, that is an accepted risk.

For each sops file, reissue every value at its source (the Cloudflare token,
database passwords, SMTP and Telegram credentials, the runner token and so on)
and write the new value with `sops edit` or `sops set`. This lists the files:

```sh
git ls-files -z | xargs -0 grep -l -E '^sops:|^[[:space:]]*"sops":[[:space:]]*\{' | grep -vx .sops.yaml
```

Only then is the migration done.

## New or rebuilt host

A host makes its hybrid key on its first activation with this module, and a
rebuilt host makes a new one. Until its files are re-keyed to that key, it
cannot decrypt them. Read its recipient as in step 1, write a recipients file
with that one line (the host's anchor and the recipient), run step 4 with it,
and deploy.
