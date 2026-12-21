{ config, ... }:

{
  # One store entry holds the whole env file: RESTIC_REPOSITORY,
  # RESTIC_PASSWORD, B2_ACCOUNT_ID and B2_ACCOUNT_KEY.
  alcachofa.labSecrets.files."postgres-backup-restic.env".content = "partridge_backup_env";

  services.postgresqlBackup = {
    enable = true;
    backupAll = true;
    compression = "zstd";
    compressionLevel = 6;
    location = "/var/backup/postgresql";
    startAt = "*-*-* 02:00:00";
  };

  services.restic.backups = {
    partridge-postgres = {
      paths = [ "/var/backup/postgresql" ];
      environmentFile = config.alcachofa.labSecrets.files."postgres-backup-restic.env".path;
      initialize = true;
      pruneOpts = [
        "--keep-daily 3"
        "--keep-weekly 4"
      ];
      timerConfig = {
        OnCalendar = "*-*-* 03:00:00";
        Persistent = true;
        RandomizedDelaySec = "30m";
      };
    };

    partridge-postgres-check = {
      paths = [ ];
      environmentFile = config.alcachofa.labSecrets.files."postgres-backup-restic.env".path;
      checkOpts = [
        "--read-data-subset=10%"
        "--retry-lock 2h"
      ];
      timerConfig = {
        OnCalendar = "Wed *-*-* 05:15:00";
        Persistent = true;
        RandomizedDelaySec = "30m";
      };
    };
  };

  systemd.services.restic-backups-partridge-postgres.after = [
    "postgresqlBackup.service"
  ];

  systemd.timers.postgresqlBackup.timerConfig.Persistent = true;
}
