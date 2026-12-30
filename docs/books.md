# Books on Kite

[Calibre-Web](https://github.com/janeczku/calibre-web) serves the household's
ebooks at `https://books.alcachofa.faith/` and syncs them to Kobos. It is set up
in [`nixos/hosts/kite/books.nix`](../nixos/hosts/kite/books.nix).

## The library

The books are a Calibre library in `/data/full/books` on Kite, so they go to
Backblaze and Fourth with the rest of `/data/full`.

Add books with **Upload** in Calibre-Web. Do not open this copy in desktop
Calibre: two programs writing to one library can damage it. Desktop Calibre
keeps its own library, and finished files are uploaded from there.

Accounts, Kobo links and what has been synced are in `/var/lib/calibre-web`,
which is not backed up. If it is lost, make the accounts again and repeat the
Kobo setup below. The books are not affected.

Calibre-Web does not start until `/data/full/books/metadata.db` exists. To put a
library in place:

```sh
sudo install -d -o calibre-web -g calibre-web -m 2750 /data/full/books
sudo cp -r <library>/. /data/full/books/
sudo chown -R calibre-web:calibre-web /data/full/books
sudo systemctl start calibre-web
```

## DNS

The name is managed outside this repository, like Photoview's. It needs a public
alias of `kite.ts.alcachofa.faith`, and an entry on the home network pointing at
Kite's LAN address. A Kobo cannot join the tailnet, so it relies on the second
and only syncs at home.

## First login

Sign in as `admin` with the password `admin123` and change it straight away.
Then make an account for each reader under **Admin**, allowing downloads.

## Set up a Kobo

1. Sign in to Calibre-Web as the Kobo's reader. In their profile, choose
   **Create/View** under Kobo Sync Token and copy the address it shows.
2. Plug the Kobo into a computer and open `.kobo/Kobo/Kobo eReader.conf`.
3. Keep a copy of the `api_endpoint=` line under `[OneStoreServices]`, then
   replace its value with the copied address.
4. Eject the Kobo and sync it on the home Wi-Fi.

The address works as a password for that reader's books, so keep it private.
Requests Calibre-Web does not handle are passed on to Kobo, so the shop and
bought books keep working. Putting the original line back undoes the setup.

By default a Kobo gets every book. To choose, tick **Sync only books in selected
shelves with Kobo** in the reader's profile, and mark a shelf to sync.

Only EPUBs sync. They are converted to Kobo's own format, which is saved beside
the original. Convert MOBI and AZW3 books in desktop Calibre and upload the
result.
