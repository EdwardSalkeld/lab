{
  config,
  lib,
  pkgs,
  homecloudPackage,
  ...
}:

let
  user = "homecloud";
  domain = "files.alcachofa.faith";
  port = 8084;
  environmentFile = config.alcachofa.labSecrets.files."homecloud.env".path;
  environment = {
    HOMECLOUD_DATABASE_URL = "postgresql:///${user}?host=/run/postgresql&user=${user}";
    HOMECLOUD_LISTEN_ADDR = "127.0.0.1:${toString port}";
    HOMECLOUD_ORIGIN = "https://${domain}";
    HOMECLOUD_SHARE_ORIGIN = "https://share.salkeld.net";
  };
  # For `homecloud enrol` and `homecloud check-storage`, with the service's own
  # settings and user.
  manage = pkgs.writeShellScriptBin "homecloud" ''
    exec /run/wrappers/bin/sudo ${config.systemd.package}/bin/systemd-run \
      --quiet --pipe --wait --collect \
      --uid=${user} --gid=${user} \
      --property=EnvironmentFile=${environmentFile} \
      ${
        lib.concatStringsSep " " (
          lib.mapAttrsToList (name: value: lib.escapeShellArg "--setenv=${name}=${value}") environment
        )
      } \
      ${lib.getExe homecloudPackage} "$@"
  '';
in
{
  # One store entry holds the whole env file: HOMECLOUD_S3_ENDPOINT,
  # HOMECLOUD_S3_ACCESS_KEY_ID and HOMECLOUD_S3_SECRET_ACCESS_KEY. It belongs to
  # root because the service's user does not exist until the first switch, and
  # an owner that is missing would make the host refuse its whole bundle.
  alcachofa.labSecrets.files."homecloud.env" = {
    content = "partridge_homecloud_env";
    restartUnits = [ "homecloud.service" ];
  };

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

  # No allow-list: the app has its own passkey login.
  alcachofa.partridge.reverseProxy.routes.${domain}.port = port;

  # Files sent from a phone's share menu come through here, not straight to R2.
  # The app allows 100 MB each, and has to pass one on before it can answer.
  services.nginx.virtualHosts.${domain}.locations."= /api/inbox" = {
    proxyPass = "http://127.0.0.1:${toString port}";
    extraConfig = ''
      client_max_body_size 101m;
      proxy_read_timeout 15m;
    '';
  };

  systemd.services.homecloud = {
    description = "Homecloud file store";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "postgresql.service"
      "postgresql-setup.service"
    ];
    requires = [
      "postgresql.service"
      "postgresql-setup.service"
    ];
    inherit environment;
    serviceConfig = {
      User = user;
      Group = user;
      EnvironmentFile = environmentFile;
      ExecStart = "${lib.getExe homecloudPackage} serve";
      CapabilityBoundingSet = "";
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectProc = "invisible";
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [ "@system-service" ];
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}
