{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.alcachofa.kite.freshrssBackupPull;
  keys = import ../../freshrss-backup-keys.nix;
  ready = keys.falconHostKey != null && keys.kitePullKey != null && keys.kiteTailnetAddresses != [ ];
  user = "freshrss-backup";
  source = "freshrss-backup@falcon.ts.alcachofa.faith";
  # Under /data/full, so the weekly restic job and Fourth's local copy carry
  # it with the rest of the disk.
  destination = "/data/full/freshrss-backup";
  stateDirectory = "freshrss-backup-pull";
  keyFile = "/var/lib/${stateDirectory}/id_ed25519";
  # Falcon keeps eight state archives and two exports for each user, so one
  # pull never has more than that to fetch.
  maxNewArchives = 8;
  maxNewExports = 2;
  maxUsers = 4;
  maxFileSize = "1G";
  maxTotalBytes = 20 * 1024 * 1024 * 1024;
  keepCount = 8;
  keepDays = 60;
  knownHosts = pkgs.writeText "freshrss-backup-pull-known-hosts" ''
    falcon.ts.alcachofa.faith ${toString keys.falconHostKey}
  '';
  ssh = builtins.concatStringsSep " " [
    "ssh"
    "-F none"
    "-i ${keyFile}"
    "-o IdentitiesOnly=yes"
    "-o BatchMode=yes"
    "-o StrictHostKeyChecking=yes"
    "-o UserKnownHostsFile=${knownHosts}"
    "-o GlobalKnownHostsFile=/dev/null"
    "-o ConnectTimeout=30"
    "-o ServerAliveInterval=30"
  ];
in
{
  options.alcachofa.kite.freshrssBackupPull = {
    enable = lib.mkEnableOption "pulling Falcon's FreshRSS backups onto Kite's data disk";
  };

  config = lib.mkIf cfg.enable {
    warnings = lib.optionals (!ready) [
      "nixos/freshrss-backup-keys.nix is incomplete: FreshRSS backups are not pulled."
    ];

    users.groups.${user} = { };
    users.users.${user} = {
      isSystemUser = true;
      group = user;
    };
    # The initial key is generated on Kite before this configuration creates
    # the service user. Give that user access when the configuration switches.
    systemd.tmpfiles.rules = [
      "d /var/lib/${stateDirectory} 0700 ${user} ${user} -"
      "z ${keyFile} 0600 ${user} ${user} -"
      "z ${keyFile}.pub 0644 ${user} ${user} -"
    ];
    # Fourth reads /data as edward, and logs an rsync error for anything it
    # cannot open.
    users.users.edward.extraGroups = [ user ];

    # A key of its own, not the host key: the client that uses it reads what
    # Falcon sends, and the host key also decrypts this host's secrets. It
    # exists before the pull is switched on, because its public half has to
    # go in the repo first.
    systemd.services.freshrss-backup-pull-key = {
      description = "Create the key Kite pulls FreshRSS backups with";
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = "!${keyFile}";
      serviceConfig = {
        Type = "oneshot";
        User = user;
        Group = user;
        StateDirectory = stateDirectory;
        StateDirectoryMode = "0700";
        ExecStart = "${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N \"\" -C freshrss-backup-pull@kite -f ${keyFile}";
      };
    };

    # A unit of its own, as root, because the pull cannot see /data. tmpfiles
    # would create the directory on the root filesystem if /data were not
    # mounted.
    systemd.services.freshrss-backup-pull-directory = lib.mkIf ready {
      description = "Create the directory FreshRSS backups are pulled into";
      unitConfig.RequiresMountsFor = [ "/data" ];
      unitConfig.AssertPathIsMountPoint = "/data";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.coreutils}/bin/install -d -o ${user} -g ${user} -m 2750 ${destination}";
      };
    };

    systemd.services.freshrss-backup-pull = lib.mkIf ready {
      description = "Pull Falcon's FreshRSS backups";
      requires = [ "freshrss-backup-pull-directory.service" ];
      after = [
        "freshrss-backup-pull-directory.service"
        "network-online.target"
        "tailscaled.service"
      ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.openssh
        pkgs.rsync
      ];
      script = ''
        usage=$(du --summarize --bytes ${destination} | cut -f1)
        if [ "$usage" -gt ${toString maxTotalBytes} ]; then
          echo "${destination} holds $usage bytes, over its budget: not pulling" >&2
          exit 1
        fi

        # Falcon faces the internet, so nothing it sends is trusted. Nothing
        # already pulled is overwritten or deleted on its say-so. Without
        # --times a file's mtime is when it arrived here, not what Falcon
        # claims. The time limit leaves the checks below time to run.
        marker=$(mktemp)
        status=0
        timeout 20m rsync --recursive --perms --chmod=D2750,F0640 \
          --ignore-existing --prune-empty-dirs --timeout=300 \
          --include='/state-*.tar.gz' \
          --include='/sqlite/' --include='/sqlite/*/' \
          --include='/sqlite/*/*.sqlite' --exclude='*' \
          --rsh="${ssh}" \
          ${source}:/ ${destination}/ || status=$?

        # Only rsync 3.2.5 and later hold the sender to the rules above, so
        # remove whatever else is here.
        find ${destination} -mindepth 1 -maxdepth 1 \
          ! \( -type f -name 'state-*.tar.gz' \) ! \( -type d -name sqlite \) \
          -exec rm -rf -- {} +
        if [ -d ${destination}/sqlite ]; then
          find ${destination}/sqlite -mindepth 1 -maxdepth 1 \
            \( ! -type d -o -name '.*' \) -exec rm -rf -- {} +
          find ${destination}/sqlite -mindepth 2 -maxdepth 2 \
            ! \( -type f -name '*.sqlite' \) -exec rm -rf -- {} +
        fi

        arrived() {
          find "$1" -maxdepth 1 -type f -name "$2" -newer "$marker" -printf x | wc -c
        }
        excess=0
        users=0
        [ "$(arrived ${destination} 'state-*.tar.gz')" -le ${toString maxNewArchives} ] || excess=1
        for exports in ${destination}/sqlite/*/; do
          [ -d "$exports" ] || continue
          users=$((users + 1))
          [ "$(arrived "$exports" '*.sqlite')" -le ${toString maxNewExports} ] || excess=1
        done
        [ "$users" -le ${toString maxUsers} ] || excess=1
        if [ "$excess" -eq 1 ]; then
          find ${destination} -type f -newer "$marker" -delete
          find ${destination} -mindepth 2 -type d -empty -delete
          echo "Falcon sent more than its backup job keeps: discarded this pull" >&2
          exit 1
        fi
        if [ "$status" -ne 0 ]; then
          exit "$status"
        fi

        # A count alone would let a burst of new names push out every good
        # copy, so a file also has to have been here ${toString keepDays} days.
        cutoff=$(($(date +%s) - ${toString (keepDays * 86400)}))
        prune() {
          find "$1" -maxdepth 1 -type f -name "$2" -printf '%T@ %p\0' \
            | sort --zero-terminated -nr \
            | tail --zero-terminated -n +${toString (keepCount + 1)} \
            | while IFS=' ' read -r -d "" stamp file; do
              if [ "''${stamp%.*}" -lt "$cutoff" ]; then
                rm -f -- "$file"
              fi
            done
        }
        prune ${destination} 'state-*.tar.gz'
        for exports in ${destination}/sqlite/*/; do
          [ -d "$exports" ] || continue
          prune "$exports" '*.sqlite'
        done

        # Falcon's job is weekly. Fail, and so raise the failed-unit alert,
        # when it has stopped producing archives or they have stopped arriving.
        newest=$(find ${destination} -maxdepth 1 -type f -name 'state-*.tar.gz' \
          -mmin -11520 -print -quit)
        if [ -z "$newest" ]; then
          echo "No FreshRSS state archive from the last eight days" >&2
          exit 1
        fi
        echo "FreshRSS backups are current: $newest"
      '';
      serviceConfig = {
        Type = "oneshot";
        User = user;
        Group = user;
        UMask = "0027";
        # The kernel holds each file to this, whatever size Falcon declares.
        LimitFSIZE = maxFileSize;
        # The unit sees an empty /data holding only its own directory, so it
        # needs no access to the rest of the disk and can read none of it.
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
        TimeoutStartSec = "30min";
      };
    };

    # After Falcon's Sunday 03:15 UTC job, and daily so that a missed pull is
    # retried before the Monday 06:30 restic run. A daily run needs no
    # catch-up.
    systemd.timers.freshrss-backup-pull = lib.mkIf ready {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 05:30:00 Europe/London";
        Persistent = false;
      };
    };
  };
}
