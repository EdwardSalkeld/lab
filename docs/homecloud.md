# Homecloud

[Homecloud](https://github.com/EdwardSalkeld/homecloud) is a personal file
store at `https://files.alcachofa.faith/`. Its
[design](https://github.com/EdwardSalkeld/homecloud/blob/main/docs/design.md)
covers how it works.

| Part | Where |
| --- | --- |
| App | `homecloud.service` on Partridge, `nixos/hosts/partridge/homecloud.nix` |
| Names, folders, links and passkeys | The `homecloud` database on Partridge, in its nightly dump |
| File contents | Cloudflare R2, bucket `homecloud-files` |
| Mirror of the contents | `homecloud-mirror` on Kite, `nixos/hosts/kite/homecloud-mirror.nix` |

It has its own passkey login, so its route has no allow-list.

## Secrets

Two entries in the secrets store, each a whole env file. Add both **before**
merging a change that declares them.

`partridge_homecloud_env`, for an R2 token with Object Read & Write on
`homecloud-files` and `homecloud-shared`:

```
HOMECLOUD_S3_ENDPOINT=https://<account ID>.r2.cloudflarestorage.com
HOMECLOUD_S3_ACCESS_KEY_ID=...
HOMECLOUD_S3_SECRET_ACCESS_KEY=...
```

`kite_homecloud_mirror_env`, for a second token with Object Read only on
`homecloud-files`:

```
RCLONE_CONFIG_R2_ENDPOINT=https://<account ID>.r2.cloudflarestorage.com
RCLONE_CONFIG_R2_ACCESS_KEY_ID=...
RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=...
```

## Commands on Partridge

```sh
homecloud check-storage   # tries every storage operation the app needs
homecloud enrol           # prints a one-time link that registers a passkey
homecloud create-agent Billy  # prints a new token for Billy, replacing the old one
```

`homecloud enrol` is for the first passkey, and for getting back in after
losing them all.

An agent's token can upload files, add and read pastes, and ask to share its own
files. It can also see the names of all files outside folders hidden from agents.
It can read a paste only if it has the link, and any other file only once that is
approved in the app. Creating a public link needs approval too. Billy's token is in its own encrypted secrets,
as `homecloud/billy-agent`, not in the lab secrets store.

## Sending from an iPhone

Settings in the app has the steps for the shortcut. The files go through nginx
on Partridge to `/api/inbox`, unlike uploads from a browser, which go straight
to R2. That address has its own size limit in `homecloud.nix`.

## Mirror

Kite copies the bucket to `/data/full/homecloud-files/current` daily at 04:45,
so it reaches Backblaze and Fourth with the rest of `/data/full`. A file gone
from the bucket moves to `deleted/<date>` beside it and is kept for 30 days.
Files are named by ID; the database holds their real names, so a restore needs
both.

After the first deploy, run it once and check the result:

```sh
sudo systemctl start homecloud-mirror.service
sudo ls /data/full/homecloud-files/current
```

## Updating

`flake.nix` pins a commit. Change it and run `nix flake lock`.
