{
  config,
  pkgs,
  bitwardenMirrorPackage,
  ...
}:

let
  user = "bitwarden-mirror";
  group = "bitwarden-mirror";
in
{
  # One store entry holds the whole env file: SOURCE_BW_CLIENTID,
  # SOURCE_BW_CLIENTSECRET, SOURCE_BW_MASTER_PASSWORD and the same three for
  # DEST_BW_.
  alcachofa.labSecrets.files."bitwarden-mirror.env" = {
    content = "partridge_bitwarden_mirror_env";
    owner = user;
    inherit group;
  };

  users.groups.${group} = { };
  users.users.${user} = {
    isSystemUser = true;
    inherit group;
    home = "/var/lib/bitwarden-mirror";
    createHome = true;
  };

  systemd.services.bitwarden-vaultwarden-mirror = {
    description = "Refresh Vaultwarden mirror from Bitwarden cloud";
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "vaultwarden.service"
    ];
    path = [
      bitwardenMirrorPackage
      pkgs.bitwarden-cli
    ];
    serviceConfig = {
      Type = "oneshot";
      User = user;
      Group = group;
      EnvironmentFile = config.alcachofa.labSecrets.files."bitwarden-mirror.env".path;
      ExecStart = "${bitwardenMirrorPackage}/bin/bitwarden-mirror";
      Restart = "on-failure";
      RestartSec = "15m";
      RuntimeDirectory = "bitwarden-mirror";
      RuntimeDirectoryMode = "0700";
      StateDirectory = "bitwarden-mirror";
      StateDirectoryMode = "0700";
      PrivateTmp = true;
      NoNewPrivileges = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [
        "/run/bitwarden-mirror"
        "/var/lib/bitwarden-mirror"
      ];
    };
  };

  systemd.timers.bitwarden-vaultwarden-mirror = {
    description = "Nightly Vaultwarden mirror refresh";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 03:20:00";
      Persistent = true;
      RandomizedDelaySec = "20m";
      Unit = "bitwarden-vaultwarden-mirror.service";
    };
  };
}
