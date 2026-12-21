{
  pkgs,
  cityListPackages,
  ...
}:

let
  user = "city_list";
  domain = "city-list.alcachofa.faith";
  port = 8083;
  secretKeyFile = "/var/lib/city-list-secrets/secret.env";
  databaseEnvironment = {
    POSTGRES_HOST = "/run/postgresql";
    POSTGRES_DB = user;
    POSTGRES_USER = user;
    DEBUG = "0";
  };
  # For one-off commands such as createsuperuser. It runs as the app user so
  # peer authentication lets it into the database.
  manage = pkgs.writeShellScriptBin "city-list-manage" ''
    exec /run/wrappers/bin/sudo -u ${user} ${pkgs.coreutils}/bin/env \
      ${
        pkgs.lib.concatStringsSep " " (
          pkgs.lib.mapAttrsToList (name: value: "${name}=${value}") databaseEnvironment
        )
      } \
      ${cityListPackages.manage}/bin/city-list-manage "$@"
  '';
in
{
  users.groups.${user} = { };
  users.users.${user} = {
    isSystemUser = true;
    group = user;
  };

  environment.systemPackages = [ manage ];

  services.postgresql.ensureDatabases = [ user ];
  services.postgresql.ensureUsers = [
    {
      name = user;
      ensureDBOwnership = true;
    }
  ];

  # The app has no login on its API, so the proxy's allow-list is what keeps it
  # to the home LAN and the tailnet.
  alcachofa.partridge.reverseProxy.routes.${domain} = {
    inherit port;
    allowedCIDRs = [
      "10.4.0.0/23"
      "100.64.0.0/10"
      "fd7a:115c:a1e0::/48"
    ];
  };
  alcachofa.remoteDeploy.postSwitchHttpChecks = [
    "http://127.0.0.1:${toString port}/api/"
  ];

  # Django only uses the key to sign admin sessions, so generating it on the
  # host keeps it out of the secrets store; losing it in a rebuild just logs the admin out.
  systemd.services.city-list-secrets = {
    description = "Create the City List secret key on first start";
    before = [ "city-list.service" ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "city-list-secrets";
      StateDirectoryMode = "0700";
      UMask = "0077";
      RemainAfterExit = true;
    };
    script = ''
      set -o pipefail
      if [ ! -s ${secretKeyFile} ]; then
        {
          printf 'SECRET_KEY='
          ${pkgs.openssl}/bin/openssl rand -hex 32 | tr -d '\n'
          printf '\n'
        } > ${secretKeyFile}.tmp
        mv ${secretKeyFile}.tmp ${secretKeyFile}
      fi
    '';
  };

  systemd.services.city-list = {
    description = "City List web and API service";
    wantedBy = [ "multi-user.target" ];
    after = [
      "postgresql.service"
      "postgresql-setup.service"
      "city-list-secrets.service"
    ];
    requires = [
      "postgresql.service"
      "postgresql-setup.service"
      "city-list-secrets.service"
    ];
    environment = databaseEnvironment // {
      CITY_LIST_HOST = "127.0.0.1";
      CITY_LIST_PORT = toString port;
      GUNICORN_CMD_ARGS = "--no-control-socket";
    };
    serviceConfig = {
      User = user;
      Group = user;
      EnvironmentFile = [ secretKeyFile ];
      ExecStartPre = "${cityListPackages.manage}/bin/city-list-manage migrate --noinput";
      ExecStart = "${cityListPackages.api}/bin/city-list";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}
