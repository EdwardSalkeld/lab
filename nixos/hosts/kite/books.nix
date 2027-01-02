# Edward and Hannah's ebooks, with sync to their Kobos. See docs/books.md.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Under /data/full, so the weekly restic job and Fourth's local copy carry it
  # with the rest of the disk.
  library = "/data/full/books";
  # Makes the flavour of EPUB that Kobos page through best. Calibre-Web only
  # accepts it under the name of its release download, so the module's
  # enableKepubify, which gives the plain name, does nothing.
  kepubify = pkgs.linkFarm "calibre-web-kepubify" {
    kepubify-linux-64bit = lib.getExe' pkgs.kepubify "kepubify";
  };
in
{
  services.calibre-web = {
    enable = true;
    # Kobo sync hides itself unless this optional dependency is present.
    package = pkgs.calibre-web.overridePythonAttrs (old: {
      dependencies = old.dependencies ++ [ pkgs.python3Packages.jsonschema ];
    });
    listen.ip = "127.0.0.1";
    options = {
      calibreLibrary = library;
      enableBookUploading = true;
    };
  };

  # Fourth reads /data as edward, and logs an rsync error for anything it
  # cannot open.
  users.users.edward.extraGroups = [ config.services.calibre-web.group ];

  systemd.services.calibre-web = {
    after = [ "data.mount" ];
    wants = [ "data.mount" ];
    # Skipped, not failed, until a library is there: the first deploy comes
    # before the books are copied in.
    unitConfig = {
      ConditionPathIsMountPoint = "/data";
      ConditionPathExists = "${library}/metadata.db";
    };
    # The module has no options for these. They go in after its own step, which
    # creates the settings table.
    serviceConfig.ExecStartPre = lib.mkAfter [
      (pkgs.writeShellScript "calibre-web-kobo" ''
        # The proxy setting passes what Calibre-Web does not handle on to Kobo,
        # so books bought from its shop still arrive.
        ${pkgs.sqlite}/bin/sqlite3 /var/lib/${config.services.calibre-web.dataDir}/app.db \
          "update settings set config_kobo_sync = 1, config_kobo_proxy = 1, config_external_port = 443, config_kepubifypath = '${kepubify}'"
      '')
    ];
  };
}
