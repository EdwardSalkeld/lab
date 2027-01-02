# City List on Partridge

City List is a list of places in Leeds worth going to, or worth remembering.
It runs on Partridge behind the HTTPS reverse proxy at
`https://city-list.alcachofa.faith/`. The app listens only on loopback and
PostgreSQL uses peer authentication over its local socket. The `city_list`
database is included in Partridge's existing PostgreSQL backup job.

The API under `/api/` has no login, because an agent on the home network uses
it to add places. The proxy's allow-list of the home LAN and tailnet is the
only thing in front of it, so do not add a public proxy for this name.

The name has to be a public alias of `partridge.ts.alcachofa.faith`, managed
outside this repository, so it resolves to Partridge's tailnet address. The
proxy adds the name to Partridge's DNS-validated ACME certificate. A LAN
client that is not on the tailnet cannot resolve its way to the app by this
name.

The Django admin at `/admin/` does have a login. Create the first user over a
secure shell on Partridge with:

```sh
city-list-manage createsuperuser
```

`city-list-manage` runs any `manage.py` command as the app's user, for example
`city-list-manage dumpdata places` for a copy of the data. It does not load
the secret key, which none of those commands need.

The secret key that signs admin sessions is generated on Partridge on first
start, in a root-only file under `/var/lib/city-list-secrets`. It is not backed
up; if it is lost a new one is generated and the admin has to log in again.

The service runs database migrations at startup and restarts on failure. A
migration that fails stops the unit from starting, which fails the deploy and
rolls Partridge back. Check `systemctl status city-list` and
`journalctl -u city-list` if it fails to start.

The app is built by the flake in
[EdwardSalkeld/city-list](https://github.com/EdwardSalkeld/city-list). When its
tests pass on `main`, a workflow there opens a pull request here that moves the
`city-list` entry in `flake.lock`; merging it deploys. To move it by hand, run
`nix flake update city-list`.
