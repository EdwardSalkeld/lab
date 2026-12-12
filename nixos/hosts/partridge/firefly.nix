{ config, pkgs, ... }:

let
  domain = "firefly.alcachofa.faith";
  dataDir = "/var/lib/firefly-iii";
  appKey = "${dataDir}/app-key";
  fireflyLocales = pkgs.glibcLocales.override {
    allLocales = false;
    locales = [
      "en_US.UTF-8/UTF-8"
      "en_GB.UTF-8/UTF-8"
    ];
  };
in
{
  assertions = [
    {
      assertion = builtins.hasAttr config.systemd.services.firefly-iii-key.serviceConfig.User config.users.users;
      message = "Firefly's key service requires an existing service user.";
    }
    {
      assertion = builtins.hasAttr config.systemd.services.firefly-iii-key.serviceConfig.Group config.users.groups;
      message = "Firefly's key service requires an existing service group.";
    }
  ];

  services.postgresql.ensureDatabases = [ "firefly-iii" ];
  services.postgresql.ensureUsers = [
    {
      name = "firefly-iii";
      ensureDBOwnership = true;
    }
  ];

  services.firefly-iii = {
    enable = true;
    enableNginx = true;
    virtualHost = domain;
    poolConfig = {
      pm = "dynamic";
      "pm.max_children" = 3;
      "pm.start_servers" = 1;
      "pm.min_spare_servers" = 1;
      "pm.max_spare_servers" = 2;
      "env[LOCALE_ARCHIVE]" = "${fireflyLocales}/lib/locale/locale-archive";
    };
    settings = {
      APP_KEY_FILE = appKey;
      APP_URL = "https://${domain}";
      DB_CONNECTION = "pgsql";
      DB_DATABASE = "firefly-iii";
      DB_USERNAME = "firefly-iii";
      SITE_OWNER = "edsalkeld@fastmail.com";
    };
  };

  # glibc can cache the locale archive before PHP-FPM applies pool variables.
  systemd.services.phpfpm-firefly-iii.environment.LOCALE_ARCHIVE =
    "${fireflyLocales}/lib/locale/locale-archive";

  # The daily firefly-iii-cron timer depends on it; see the note on postgresql
  # in configuration.nix.
  systemd.services.firefly-iii-setup.stopIfChanged = false;

  # Keep the key stable across restarts; it is needed to decrypt existing data.
  systemd.services.firefly-iii-key = {
    description = "Create the Firefly application key on first start";
    requires = [
      "postgresql.service"
      "postgresql-setup.service"
    ];
    after = [
      "postgresql.service"
      "postgresql-setup.service"
    ];
    before = [ "firefly-iii-setup.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = config.services.firefly-iii.user;
      Group = config.services.firefly-iii.group;
      UMask = "0077";
    };
    script = ''
      set -eu
      if [ ! -s ${appKey} ]; then
        initialized="$(${config.services.postgresql.package}/bin/psql -d firefly-iii -Atqc "SELECT to_regclass('public.users') IS NOT NULL")"
        if [ "$initialized" = "t" ]; then
          echo "Firefly database already exists but its application key is missing; restore the key from backup." >&2
          exit 1
        fi
        ${pkgs.openssl}/bin/openssl rand -hex 16 > ${appKey}.tmp
        mv ${appKey}.tmp ${appKey}
      fi
    '';
  };
  systemd.services.firefly-iii-setup = {
    requires = [
      "postgresql.service"
      "postgresql-setup.service"
      "firefly-iii-key.service"
    ];
    after = [
      "postgresql.service"
      "postgresql-setup.service"
      "firefly-iii-key.service"
    ];
  };

  security.acme.certs."partridge.int.alcachofa.faith".extraDomainNames = [ domain ];
  services.nginx.virtualHosts.${domain} = {
    forceSSL = true;
    useACMEHost = "partridge.int.alcachofa.faith";
    extraConfig = ''
      allow 10.4.0.0/23;
      allow 100.64.0.0/10;
      allow fd7a:115c:a1e0::/48;
      deny all;
    '';
  };

  # PostgreSQL dumps are already backed up; the app key, OAuth keys and any
  # uploaded files must be restored alongside the database.
  services.restic.backups.partridge-postgres.paths = [ dataDir ];
}
