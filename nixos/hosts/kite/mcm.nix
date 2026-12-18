{
  config,
  lib,
  mediaCollectionManagerPackages,
  ...
}:

let
  cfg = config.alcachofa.kite.mcm;
  mcmUnits = [
    "mcm-migrate.service"
    "mcm-api.service"
    "mcm-worker.service"
  ];
  # Keep the existing Wantlist-named state in place. Renaming it would require
  # moving persistent data.
  common = {
    after = [
      "data.mount"
      "media.mount"
      "network-online.target"
      # The database is reached over the tailnet.
      "tailscaled.service"
      "var-lib-wantlist.mount"
    ];
    wants = [
      "network-online.target"
      "tailscaled.service"
    ];
    unitConfig.ConditionPathIsMountPoint = [
      "/data"
      "/media"
    ];
    environment = {
      BEETSDIR = cfg.beetsDir;
      HOME = "/var/lib/wantlist";
      MCM_BEETS_DIRECTORY = cfg.musicDir;
      # The migrated Beets DB still stores this historical prefix. MCM translates
      # it only while building its read-only MPD track cache; it never exposes it.
      MCM_LEGACY_MUSIC_DIR = "/home/edward/.config/beets/library";
      # The MCM worker owns the weekday radio handoff: load the dated programme at 07:00
      # and start the untouched queue at 09:00, both in Europe/London.
      MCM_MPD_HOST = "127.0.0.1";
      MCM_NAVIDROME_URL = "https://navidrome.alcachofa.faith";
      MCM_NAVIDROME_USERNAME = "billy";
      # The watched inbox contains user drops. Stage imports outside it so the
      # watcher cannot rediscover the worker's temporary numbered directories.
      MCM_IMPORT_INBOX_PATH = "${cfg.beetsDir}/mcm-staging";
      MCM_MUSIC_DIR = cfg.musicDir;
      MCM_TV_ROOT = cfg.tvRoot;
      MCM_FILM_ROOT = cfg.filmRoot;
      MCM_WORKSPACE_ROOT = cfg.workspaceRoot;
      MCM_WATCHDIR_PATH = cfg.importInbox;
      # libpq takes the password from PGPASSWORD in mcm.env, so the URL holds
      # none and the store keeps the password as the one value Partridge uses.
      MCM_DATABASE_URL = "postgresql+psycopg://wantlist@${cfg.databaseHost}:5432/wantlist?connect_timeout=10";
      MCM_TRANSMISSION_SSH_KEY = config.alcachofa.labSecrets.files."mcm-transmission-ssh-key".path;
    };
    serviceConfig = {
      EnvironmentFile = [
        config.alcachofa.labSecrets.files."mcm-db.env".path
        config.alcachofa.labSecrets.files."mcm.env".path
      ];
      User = "edward";
      Group = "data";
      SupplementaryGroups = [ "media" ];
      UMask = "0027";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [
        "/var/lib/wantlist"
        cfg.beetsDir
        cfg.importInbox
        cfg.musicDir
        cfg.tvRoot
        cfg.filmRoot
        cfg.workspaceRoot
      ];
    };
  };
in
{
  options.alcachofa.kite.mcm = {
    enable = lib.mkEnableOption "Media Collection Manager services";

    beetsDir = lib.mkOption {
      type = lib.types.str;
      default = "/data/partial/record-library";
    };

    musicDir = lib.mkOption {
      type = lib.types.str;
      default = "/data/partial/record-library/library";
    };

    importInbox = lib.mkOption {
      type = lib.types.str;
      default = "/data/partial/record-library/inbox";
    };

    tvRoot = lib.mkOption {
      type = lib.types.str;
      default = "/media/tv";
    };

    filmRoot = lib.mkOption {
      type = lib.types.str;
      default = "/media/film";
    };

    workspaceRoot = lib.mkOption {
      type = lib.types.str;
      default = "/media/workspace";
    };

    databaseHost = lib.mkOption {
      type = lib.types.str;
      default = "postgres.alcachofa.faith";
      description = "PostgreSQL host for MCM's database, reached over the tailnet.";
    };
  };

  config = lib.mkIf cfg.enable {
    # systemd reads these as root before it starts the service, so only the
    # key, which rsync opens as edward, needs to be edward's.
    alcachofa.labSecrets.files."mcm-db.env" = {
      # Must match the role's password on Partridge (mcm-db.nix).
      env.PGPASSWORD = "mcm_db_password";
      restartUnits = mcmUnits;
    };
    # One store entry of VAR=value lines, so the many settings MCM needs are
    # one value to edit: the MCM_NAVIDROME_PASSWORD, MCM_SPOTIFY_*,
    # MCM_TRANSMISSION_* (except the key), MCM_NOTIFICATION_WEBHOOK_URL and
    # MCM_TYPESAFE_API_KEY settings.
    alcachofa.labSecrets.files."mcm.env" = {
      content = "kite_mcm_env";
      restartUnits = mcmUnits;
    };
    # The worker passes it to each rsync it starts, so a new key needs no
    # restart.
    alcachofa.labSecrets.files."mcm-transmission-ssh-key" = {
      content = "kite_transmission_ssh_key";
      owner = "edward";
      group = "data";
    };

    systemd.tmpfiles.rules = [
      "d /var/lib/wantlist 0750 edward data -"
    ];

    systemd.services.mcm-migrate = common // {
      description = "Apply Media Collection Manager database migrations";
      before = [
        "mcm-api.service"
        "mcm-worker.service"
      ];
      # tailscaled being started does not mean the tailnet route is up yet, and
      # the API and worker cannot start until this succeeds. Retry for several
      # minutes, then give up so that a broken migration does not loop forever.
      startLimitIntervalSec = 600;
      startLimitBurst = 30;
      serviceConfig = common.serviceConfig // {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        # Keeps the unit activating between attempts, so the API and worker
        # wait for it instead of failing on the first failed attempt.
        RestartMode = "direct";
        RestartSec = "5s";
      };
      script = ''
        exec ${mediaCollectionManagerPackages.mcm-migrate}/bin/mcm-migrate upgrade head
      '';
    };

    systemd.services.mcm-api = common // {
      description = "Media Collection Manager API and frontend";
      after = common.after ++ [ "mcm-migrate.service" ];
      requires = [ "mcm-migrate.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = common.serviceConfig // {
        Restart = "on-failure";
        RestartSec = "5s";
      };
      script = ''
        exec ${mediaCollectionManagerPackages.mcm-api}/bin/mcm-api
      '';
    };

    systemd.services.mcm-worker = common // {
      description = "Media Collection Manager worker";
      environment = common.environment // {
        MCM_TRANSMISSION_POLL_SECONDS = "600";
      };
      after = common.after ++ [ "mcm-migrate.service" ];
      requires = [ "mcm-migrate.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = common.serviceConfig // {
        Restart = "on-failure";
        RestartSec = "5s";
      };
      script = ''
        exec ${mediaCollectionManagerPackages.mcm-worker}/bin/mcm-worker
      '';
    };
  };
}
