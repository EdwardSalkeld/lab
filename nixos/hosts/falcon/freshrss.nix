{
  config,
  lib,
  pkgs,
  ...
}:

let
  domain = "freshrss-docker.falcon.alcachofa.faith";
  dataDir = "/var/lib/freshrss";
  backupDir = "/var/backups/freshrss";
  backupReader = "freshrss-backup";
  backupKeys = import ../../freshrss-backup-keys.nix;
  backupPullReady = backupKeys.kitePullKey != null && backupKeys.kiteTailnetAddresses != [ ];
  backupReaderCommand = "${pkgs.rrsync}/bin/rrsync -ro ${backupDir}";
  # The key is accepted from Kite's tailnet addresses only, and can only serve
  # the backup directory read-only to rsync.
  backupReaderKeyOptions = builtins.concatStringsSep "," [
    ''command="${backupReaderCommand}"''
    "restrict"
    ''from="${builtins.concatStringsSep "," backupKeys.kiteTailnetAddresses}"''
  ];
  # Stable nixpkgs still has 1.29.1. Keep Falcon on the security release
  # until the channel catches up, using the existing native PHP packaging.
  freshrss = pkgs.freshrss.overrideAttrs (_old: rec {
    version = "1.30.4";
    src = pkgs.fetchFromGitHub {
      owner = "FreshRSS";
      repo = "FreshRSS";
      rev = version;
      hash = "sha256-KOPMC/ckmaVWTGZiHG/GdMJz+t/9F7PkK8mDHP75DDI=";
    };
  });
in
{
  # FreshRSS state is restored from the pre-NixOS archive. Do not use the
  # services.freshrss module here: its bootstrap unit rewrites the configured
  # default user's password on every activation.
  users.groups.freshrss = { };
  users.users.freshrss = {
    isSystemUser = true;
    group = "freshrss";
    home = dataDir;
  };

  systemd.tmpfiles.settings."10-freshrss"."${dataDir}".d = {
    user = "freshrss";
    group = "freshrss";
    mode = "0770";
  };

  # Setgid, so that what the backup job writes here belongs to the reader's
  # group without the job naming it.
  systemd.tmpfiles.settings."10-freshrss"."${backupDir}".d = {
    user = "freshrss";
    group = backupReader;
    mode = "2750";
  };

  # Archives written before the directory was setgid.
  systemd.tmpfiles.settings."10-freshrss"."${backupDir}/state-*.tar.gz".z = {
    group = backupReader;
    mode = "0640";
  };

  # Kite pulls the backups through this account (see kite's
  # freshrss-backup-pull.nix). It owns nothing and can open only the backup
  # directory; the live state stays closed to it.
  users.groups.${backupReader} = { };
  users.users.${backupReader} = {
    isSystemUser = true;
    group = backupReader;
    # sshd runs the forced command through the account's shell.
    useDefaultShell = true;
    openssh.authorizedKeys.keys = lib.optionals backupPullReady [
      "${backupReaderKeyOptions} ${backupKeys.kitePullKey}"
    ];
  };
  # The account is held to the same command whatever key it is given. Last,
  # because a Match block takes every line after it.
  services.openssh.extraConfig = lib.mkAfter ''
    Match User ${backupReader}
      AllowTcpForwarding no
      PermitTTY no
      ForceCommand ${backupReaderCommand}
  '';
  # Membership lets the backup job keep the setgid bit when it sets the mode
  # of the directories it creates there.
  users.users.freshrss.extraGroups = [ backupReader ];

  warnings = lib.optionals (!backupPullReady) [
    "nixos/freshrss-backup-keys.nix is incomplete: FreshRSS backups stay on Falcon."
  ];

  security.acme = {
    acceptTerms = true;
    defaults.email = "edsalkeld@fastmail.com";
  };

  services.phpfpm.pools.freshrss = {
    user = "freshrss";
    group = "freshrss";
    phpEnv.DATA_PATH = dataDir;
    # Match upstream 1.30.4's session hardening for the native PHP pool.
    phpOptions = ''
      session.upload_progress.enabled = Off
    '';
    settings = {
      "listen.owner" = "nginx";
      "listen.group" = "nginx";
      "listen.mode" = "0600";
      "pm" = "dynamic";
      "pm.max_children" = 8;
      "pm.max_requests" = 500;
      "pm.start_servers" = 2;
      "pm.min_spare_servers" = 1;
      "pm.max_spare_servers" = 3;
      "catch_workers_output" = true;
    };
  };

  services.nginx = {
    enable = true;
    recommendedGzipSettings = true;
    recommendedOptimisation = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;

    # The combined format plus the TLS version and key-exchange group, to see
    # which clients negotiate a post-quantum hybrid (X25519MLKEM768). Set at
    # http level so every vhost on this host inherits it; nothing parses this
    # file, as Alloy ships only the journal.
    commonHttpConfig = ''
      log_format combined_tls '$remote_addr - $remote_user [$time_local] '
                              '"$request" $status $body_bytes_sent '
                              '"$http_referer" "$http_user_agent" '
                              '$ssl_protocol $ssl_curve';
      access_log /var/log/nginx/access.log combined_tls;
    '';

    virtualHosts.${domain} = {
      root = "${freshrss}/p";
      enableACME = true;
      forceSSL = true;
      # See webhooks.nix.
      extraConfig = ''
        add_header Strict-Transport-Security "max-age=31536000" always;
      '';

      locations."/" = {
        tryFiles = "$uri $uri/ /index.php?$args";
        index = "index.php index.html index.htm";
      };

      # The API uses PHP PATH_INFO, so this must match the FreshRSS module's
      # FastCGI handling rather than a generic PHP location.
      locations."~ ^.+?\\.php(/.*)?$".extraConfig = ''
        fastcgi_pass unix:${config.services.phpfpm.pools.freshrss.socket};
        fastcgi_split_path_info ^(.+\\.php)(/.*)$;
        set $path_info $fastcgi_path_info;
        fastcgi_param PATH_INFO $path_info;
        include ${pkgs.nginx}/conf/fastcgi_params;
        include ${pkgs.nginx}/conf/fastcgi.conf;
      '';
    };
  };

  systemd.services.freshrss-updater = {
    description = "FreshRSS feed updater";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment.DATA_PATH = dataDir;
    serviceConfig = {
      Type = "oneshot";
      User = "freshrss";
      Group = "freshrss";
      WorkingDirectory = freshrss;
      ExecStart = "${freshrss}/app/actualize_script.php";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ dataDir ];
    };
  };

  systemd.timers.freshrss-updater = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/5";
      Persistent = true;
    };
  };

  # FreshRSS's supported automatic export writes a portable SQLite database
  # for every user and prunes old exports itself. Pair it with an archive of
  # the remaining persistent state: config, user metadata, extensions and
  # assets. Cache is rebuildable, and a live copy of db.sqlite is deliberately
  # excluded in favour of the consistent export made immediately beforehand.
  #
  # A restore therefore needs the matching SQLite export and state archive.
  # The job leaves both in the backup directory, the only one the reader
  # account can open. Kite pulls them from there into /data/full, which its
  # restic job sends off-site.
  systemd.services.freshrss-sqlite-backup = {
    description = "FreshRSS SQLite backup";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.gzip ];
    environment.DATA_PATH = dataDir;
    script = ''
      config_file=${dataDir}/config.php
      # shellcheck disable=SC2016 # PHP expands these variables, not the shell.
      ${pkgs.php}/bin/php -r '
        $path = $argv[1];
        $config = require $path;
        $desired = ["enabled" => true, "retention" => 8];
        if (($config["auto_sqlite_export"] ?? null) !== $desired) {
          $config["auto_sqlite_export"] = $desired;
          $temporary = "$path.tmp";
          file_put_contents($temporary, "<?php\nreturn " . var_export($config, true) . ";\n");
          rename($temporary, $path);
        }
      ' "$config_file"
      ${freshrss}/cli/export-sqlite-auto.php
      ${pkgs.findutils}/bin/find ${dataDir}/users -path '*/sqlite-backups/*.sqlite' \
        -type f -exec ${pkgs.coreutils}/bin/chmod 0600 {} +

      # Publish a copy of each user's newest export. Only two are kept here:
      # FreshRSS retains its own eight, and the puller keeps its own history.
      for exports in ${dataDir}/users/*/sqlite-backups; do
        [ -d "$exports" ] || continue
        newest=$(${pkgs.findutils}/bin/find "$exports" -maxdepth 1 -type f \
          -name '*.sqlite' -printf '%T@ %p\n' \
          | ${pkgs.coreutils}/bin/sort -n \
          | ${pkgs.coreutils}/bin/tail -n 1 \
          | ${pkgs.coreutils}/bin/cut -d' ' -f2-)
        [ -n "$newest" ] || continue
        user=$(${pkgs.coreutils}/bin/basename "$(${pkgs.coreutils}/bin/dirname "$exports")")
        published=${backupDir}/sqlite/$user
        name=$(${pkgs.coreutils}/bin/basename "$newest")
        ${pkgs.coreutils}/bin/mkdir -p "$published"
        ${pkgs.coreutils}/bin/chmod 2750 ${backupDir}/sqlite "$published"
        ${pkgs.findutils}/bin/find "$published" -maxdepth 1 -type f -name '.*.tmp' -delete
        ${pkgs.coreutils}/bin/cp --preserve=timestamps "$newest" "$published/.$name.tmp"
        ${pkgs.coreutils}/bin/chmod 0640 "$published/.$name.tmp"
        ${pkgs.coreutils}/bin/mv "$published/.$name.tmp" "$published/$name"
        ${pkgs.findutils}/bin/find "$published" -maxdepth 1 -type f \
          -name '*.sqlite' -printf '%T@ %p\n' \
          | ${pkgs.coreutils}/bin/sort -nr \
          | ${pkgs.coreutils}/bin/tail -n +3 \
          | ${pkgs.coreutils}/bin/cut -d' ' -f2- \
          | ${pkgs.findutils}/bin/xargs --no-run-if-empty ${pkgs.coreutils}/bin/rm -f
      done

      timestamp=$(${pkgs.coreutils}/bin/date --utc +%Y%m%dT%H%M%SZ)
      temporary_archive=${backupDir}/.state-$timestamp.tar.gz.tmp
      archive=${backupDir}/state-$timestamp.tar.gz
      manifest=$(${pkgs.coreutils}/bin/mktemp)
      trap '${pkgs.coreutils}/bin/rm -f "$manifest" "$temporary_archive"' EXIT
      # Enumerate once, then do not re-read directory contents in tar. Live
      # SQLite/WAL and log writes change parent directory mtimes during use.
      # Directory entries are still preserved, including empty directories.
      for attempt in 1 2 3; do
        # SQLite creates and removes the WAL during checkpoints. If it vanishes
        # between readdir and stat, find exits 1 without the race flag, and
        # can print it despite the prune, so filter it again for tar.
        (cd ${dataDir} && ${pkgs.findutils}/bin/find . -ignore_readdir_race \
          \( -path './cache' -o -path './users/*/sqlite-backups' \
             -o -path './users/*/db.sqlite*' -o -name 'log*.txt' \) -prune \
          -o -print0) \
          | ${pkgs.gnugrep}/bin/grep --null-data --invert-match '/db\.sqlite[^/]*$' \
          > "$manifest"
        status=0
        ${pkgs.gnutar}/bin/tar --create --gzip --file "$temporary_archive" \
          --no-recursion --null --directory=${dataDir} \
          --files-from="$manifest" || status=$?
        if [ "$status" -eq 0 ]; then
          break
        fi
        if [ "$status" -ne 1 ] || [ "$attempt" -eq 3 ]; then
          exit "$status"
        fi
        # Discard and retry a changed metadata file, never publish a partial tar.
        ${pkgs.coreutils}/bin/sleep "$attempt"
      done
      ${pkgs.coreutils}/bin/chmod 0640 "$temporary_archive"
      ${pkgs.coreutils}/bin/mv "$temporary_archive" "$archive"
      ${pkgs.findutils}/bin/find ${backupDir} -maxdepth 1 -type f \
        -name 'state-*.tar.gz' -printf '%T@ %p\n' \
        | ${pkgs.coreutils}/bin/sort -nr \
        | ${pkgs.coreutils}/bin/tail -n +9 \
        | ${pkgs.coreutils}/bin/cut -d' ' -f2- \
        | ${pkgs.findutils}/bin/xargs --no-run-if-empty ${pkgs.coreutils}/bin/rm -f
    '';
    serviceConfig = {
      Type = "oneshot";
      User = "freshrss";
      Group = "freshrss";
      WorkingDirectory = freshrss;
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [
        dataDir
        backupDir
      ];
    };
  };

  systemd.timers.freshrss-sqlite-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "Sun *-*-* 03:15:00";
      Persistent = true;
    };
  };
}
