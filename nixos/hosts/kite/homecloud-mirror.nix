# Mirrors homecloud's files from Cloudflare R2, which otherwise holds the only
# copy of them. Files are stored by ID; their names are in Partridge's database.
{ config, pkgs, ... }:

let
  user = "homecloud-mirror";
  bucket = "homecloud-files";
  # Under /data/full, so the weekly restic job and Fourth's local copy carry
  # it with the rest of the disk.
  destination = "/data/full/homecloud-files";
  # A file gone from the bucket is set aside for this long, so a bucket emptied
  # by mistake does not empty the mirror. rclone's --max-delete is no help: it
  # deletes up to the limit before it fails.
  keepDeletedDays = 30;
in
{
  # One store entry holds the whole env file: RCLONE_CONFIG_R2_ENDPOINT,
  # RCLONE_CONFIG_R2_ACCESS_KEY_ID and RCLONE_CONFIG_R2_SECRET_ACCESS_KEY, for a
  # token that can only read the bucket. Owned by root; see
  # partridge/homecloud.nix.
  alcachofa.labSecrets.files."homecloud-mirror.env".content = "kite_homecloud_mirror_env";

  users.groups.${user} = { };
  users.users.${user} = {
    isSystemUser = true;
    group = user;
  };
  # Fourth reads /data as edward, and logs an rsync error for anything it
  # cannot open.
  users.users.edward.extraGroups = [ user ];

  # A unit of its own, as root, because the mirror cannot see /data. tmpfiles
  # would create the directory on the root filesystem if /data were not
  # mounted.
  systemd.services.homecloud-mirror-directory = {
    description = "Create the directory homecloud's files are mirrored into";
    unitConfig.RequiresMountsFor = [ "/data" ];
    unitConfig.AssertPathIsMountPoint = "/data";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.coreutils}/bin/install -d -o ${user} -g ${user} -m 2750 ${destination}";
    };
  };

  systemd.services.homecloud-mirror = {
    description = "Mirror homecloud's files from R2";
    requires = [ "homecloud-mirror-directory.service" ];
    after = [
      "homecloud-mirror-directory.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    environment = {
      RCLONE_CONFIG = "/dev/null";
      RCLONE_CONFIG_R2_TYPE = "s3";
      RCLONE_CONFIG_R2_PROVIDER = "Cloudflare";
      RCLONE_CONFIG_R2_REGION = "auto";
    };
    # A stored file never changes, so its size is enough to compare. Reading
    # times instead would cost a request for every file.
    script = ''
      ${pkgs.rclone}/bin/rclone sync r2:${bucket} ${destination}/current \
        --backup-dir "${destination}/deleted/$(date +%F)" \
        --size-only --stats-one-line --verbose
      if [ -d ${destination}/deleted ]; then
        find ${destination}/deleted -mindepth 1 -maxdepth 1 -type d \
          -mtime +${toString keepDeletedDays} -exec rm -r -- {} +
      fi
    '';
    serviceConfig = {
      Type = "oneshot";
      User = user;
      Group = user;
      UMask = "0027";
      EnvironmentFile = config.alcachofa.labSecrets.files."homecloud-mirror.env".path;
      # The unit sees an empty /data holding only its own directory.
      TemporaryFileSystem = "/data:ro";
      BindPaths = [ destination ];
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      TimeoutStartSec = "2h";
    };
  };

  # After Partridge's 02:00 database dump, so the dump never names a newer file
  # than the mirror holds, and before Monday's 06:30 restic run.
  systemd.timers.homecloud-mirror = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:45:00 Europe/London";
      Persistent = false;
    };
  };
}
