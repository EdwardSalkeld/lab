{ config, pkgs, ... }:
let
  user = "caaga";
  python = pkgs.python3.withPackages (p: [ p.psycopg2 ]);
in
{
  users.groups.caaga = { };
  users.users.caaga = {
    isSystemUser = true;
    group = user;
    # sshd runs the forced command through the account's shell.
    shell = pkgs.bashInteractive;
    openssh.authorizedKeys.keys = [
      ''restrict,expiry-time="20270120000000Z",command="${python}/bin/python ${../../../tools/caaga}/ssh_backfill.py" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJzDrezSUn2uUtp7uAK2ox5+88s1niteLV/3zQYlgXIc gvm-caaga-backfill''
    ];
  };
  systemd.tmpfiles.rules = [ "d /var/lib/caaga-backfill 0700 caaga caaga -" ];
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

  systemd.services.caaga-views = {
    description = "Provision weather tables and Grafana read access";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql-setup.service" ];
    after = [ "postgresql-setup.service" ];
    before = [
      "grafana.service"
      "caaga.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      User = user;
      RemainAfterExit = true;
    };
    script = ''
      ${config.services.postgresql.package}/bin/psql -X -1 -v ON_ERROR_STOP=1 -d caaga \
        -f ${../../../tools/caaga/schema.sql} -f ${../../../tools/caaga/weather.sql}
    '';
  };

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
      ExecStart = "${python}/bin/python ${../../../tools/caaga}/collect.py";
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
