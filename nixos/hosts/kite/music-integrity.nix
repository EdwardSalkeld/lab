{ pkgs, ... }:
{
  systemd.services.music-integrity = {
    description = "Check music library integrity";
    after = [ "data.mount" ];
    requires = [ "data.mount" ];
    serviceConfig = {
      Type = "oneshot";
      User = "navidrome";
      Group = "navidrome";
      SupplementaryGroups = [ "data" ];
      StateDirectory = "music-integrity";
      StateDirectoryMode = "0755";
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      TimeoutStartSec = "5min";
      ExecStart = "${pkgs.python3}/bin/python ${./music-integrity.py} --beets /data/partial/record-library/beets.db --navidrome /var/lib/navidrome/navidrome.db --music-root /data/partial/record-library/library --legacy-root /home/edward/.config/beets/library --output /var/lib/music-integrity";
    };
  };
  systemd.timers.music-integrity = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "3min";
      OnUnitActiveSec = "1h";
      AccuracySec = "1s";
    };
  };
  services.prometheus.exporters.node = {
    enabledCollectors = [ "textfile" ];
    extraFlags = [ "--collector.textfile.directory=/var/lib/music-integrity" ];
  };
  services.logrotate.settings.music-integrity = {
    files = "/var/lib/music-integrity/check.log";
    frequency = "weekly";
    rotate = 8;
    compress = true;
    missingok = true;
    copytruncate = true;
  };
}
