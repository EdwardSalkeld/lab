{ pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./web.nix
    ./photoview.nix
    ./mcm.nix
    ./backups.nix
    ./freshrss-backup-pull.nix
    ./music-integrity.nix
  ];

  networking.hostName = "kite";
  networking.networkmanager.enable = true;
  services.tailscale = {
    enable = true;
    openFirewall = true;
  };

  services.jellyfin = {
    enable = true;
  };

  services.navidrome = {
    enable = true;
    settings = {
      Address = "127.0.0.1";
      Port = 4533;
      MusicFolder = "/data/partial/record-library/library";
    };
  };

  # Office-stereo playback is intentionally separate from the WiiM's Spotify
  # Connect input. The passed-through PCM2902 DAC is exposed by ALSA as CODEC.
  services.mpd = {
    enable = true;
    openFirewall = true;
    settings = {
      music_directory = "/data/partial/record-library/library";
      bind_to_address = "any";
      audio_output = [
        {
          type = "alsa";
          name = "Office USB DAC";
          device = "hw:CARD=CODEC,DEV=0";
          # PCM2902 is a USB 1.1 DAC.  Keep its hardware clock at the 48 kHz
          # rate used by the clean direct ALSA test; MPD resamples library
          # material instead of asking the DAC to change rate per track.
          format = "48000:16:2";
          mixer_type = "none";
        }
      ];
    };
  };

  alcachofa.kite.mcm.enable = true;

  # Own the off-site archive; Fourth still pulls the local recovery copy.
  alcachofa.kite.backups.enable = true;

  # Falcon's FreshRSS backups ride along in /data/full.
  alcachofa.kite.freshrssBackupPull.enable = true;

  systemd.tmpfiles.rules = [
    "d /var/lib/jellyfin/cache 0750 jellyfin jellyfin -"
  ];

  # /media is a separate filesystem: adjust the existing film root only after
  # it is mounted, so the import worker can create group-owned directories.
  systemd.services.mcm-film-permissions = {
    description = "Allow media group writes to the film import root";
    wantedBy = [ "multi-user.target" ];
    requires = [ "media.mount" ];
    after = [ "media.mount" ];
    before = [ "mcm-worker.service" ];
    unitConfig.ConditionPathIsMountPoint = "/media";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      test -d /media/film && test ! -L /media/film
      ${pkgs.coreutils}/bin/chgrp media /media/film
      ${pkgs.coreutils}/bin/chmod 2775 /media/film
    '';
  };

  systemd.services.mcm-worker = {
    requires = [ "mcm-film-permissions.service" ];
    after = [ "mcm-film-permissions.service" ];
  };

  users.groups.media = {
    gid = 1001;
  };

  # GID 1000 is the historical group ownership recorded on migrated data.
  users.groups.data = {
    gid = 1000;
  };

  # The migrated /data filesystem records Edward's historical UID (1000).
  # Keep that identity on Kite so Fourth's unprivileged backup account can
  # read the existing data without relaxing filesystem permissions.
  users.users.edward = {
    uid = 1000;
    extraGroups = [
      "data"
      "jellyfin"
      "media"
    ];
  };

  # `billy` comes from the shared VM base and, as on Partridge and Falcon, is
  # deliberately in wheel. Move it away from the UID preserved on the migrated
  # data disk.
  users.users.billy = {
    uid = 1002;
    extraGroups = [ "wheel" ];
  };

  users.users.jellyfin.extraGroups = [ "media" ];
  # Most of the record library is world-readable, but some migrated artist
  # directories retain group-only access.  Both playback services need the
  # library's read group without becoming general-purpose privileged accounts.
  users.users.mpd.extraGroups = [ "data" ];
  users.users.navidrome.extraGroups = [ "data" ];

  users.users.edward.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAbd34g7lWe3qsntjGhdgLVFSSdh9BvrFDTqlNADdZvD edward@fourth"
  ];

  # Dummy values from the store, to test fourth's push end to end. Remove
  # once this host's real secrets move to lab-secrets.
  alcachofa.labSecrets.files.test.env = {
    TEST_BETA = "test_beta";
    TEST_SHARED = "test_shared";
  };

  alcachofa.remoteDeploy.postSwitchHealthchecks = [
    "jellyfin.service"
    "navidrome.service"
    "photoview.service"
    "mcm-api.service"
    "mcm-worker.service"
    "tailscaled.service"
    "qemu-guest-agent.service"
  ];

  systemd.services.jellyfin = {
    after = [
      "media.mount"
      "var-lib-jellyfin.mount"
    ];
    wants = [
      "media.mount"
      "var-lib-jellyfin.mount"
    ];
    unitConfig.ConditionPathIsMountPoint = [
      "/var/lib/jellyfin"
      "/media"
    ];
  };

  systemd.services.navidrome = {
    after = [
      "data.mount"
      "var-lib-navidrome.mount"
    ];
    wants = [
      "data.mount"
      "var-lib-navidrome.mount"
    ];
    unitConfig.ConditionPathIsMountPoint = [
      "/var/lib/navidrome"
      "/data"
    ];
  };

  environment.systemPackages = with pkgs; [
    # Deliberate operator tool for the scheduled MPD radio. MCM owns the
    # Beets-facing catalogue cache; `mpc` provides safe, inspectable queue control.
    curl
    git
    htop
    mpc
    rsync
    smartmontools
    sqlite
    tree
    vim
  ];

  system.stateVersion = "25.11";
}
