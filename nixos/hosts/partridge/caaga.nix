{ pkgs, ... }:
let
  user = "caaga";
  python = pkgs.python3.withPackages (p: [ p.psycopg2 ]);
in
{
  users.groups.caaga = { };
  users.users.caaga = {
    isSystemUser = true;
    group = user;
  };
  services.postgresql.ensureDatabases = [ user ];
  services.postgresql.ensureUsers = [
    {
      name = user;
      ensureDBOwnership = true;
    }
  ];

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "caaga-backfill" ''
      exec ${python}/bin/python ${../../../tools/caaga}/backfill.py "$@"
    '')
  ];

  systemd.services.caaga = {
    description = "Collect CAAGA allotment weather";
    requires = [ "postgresql-setup.service" ];
    wants = [ "network-online.target" ];
    after = [
      "postgresql-setup.service"
      "network-online.target"
    ];
    serviceConfig = {
      Type = "oneshot";
      User = user;
      ExecStart = "${python}/bin/python ${../../../tools/caaga/collect.py}";
      TimeoutStartSec = "60s";
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
  };
  systemd.timers.caaga = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # Aim for the station's top-of-hour report before the next five-minute update.
      OnCalendar = "*-*-* 00,06,12,18:02:00 UTC";
      RandomizedDelaySec = "60s";
      AccuracySec = "10s";
    };
  };
}
