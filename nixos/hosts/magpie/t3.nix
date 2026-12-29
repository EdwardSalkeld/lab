{
  config,
  lib,
  pkgs,
  codexPackage,
  ...
}:
let
  t3 = pkgs.callPackage ../../../pkgs/t3 { };
  tools = [
    t3
    codexPackage
    pkgs.claude-code
    pkgs.openssl
    pkgs.uv
  ];
in
{
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "claude-code";

  # The installer labels the new magpie-t3 disk once. Never format from a switch.
  fileSystems."/srv/t3" = {
    device = "/dev/disk/by-label/magpie-t3";
    fsType = "ext4";
    options = [
      "nofail"
      "x-systemd.device-timeout=5s"
    ];
  };
  users.groups.t3 = { };
  users.users.t3 = {
    isSystemUser = true;
    group = "t3";
    home = "/srv/t3/home";
    createHome = false;
    shell = pkgs.bashInteractive;
    packages = tools;
  };

  # Billy can signal T3-owned processes via SSH without general root access.
  security.sudo.extraRules = [
    {
      users = [ "billy" ];
      runAs = "t3";
      commands = [
        {
          command = "${pkgs.coreutils}/bin/kill";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  # Monitor the parent slice: oomd kills an eligible descendant, not the
  # monitored cgroup itself. A sustained stall restarts the entire T3 service.
  # Stay under system.slice so CPUWeight competes with the other services there;
  # it belongs on the slice because T3 is the slice's only child.
  systemd.slices.system-t3 = {
    description = "T3 memory pressure monitoring";
    sliceConfig = {
      ManagedOOMMemoryPressure = "kill";
      ManagedOOMMemoryPressureLimit = "80%";
      ManagedOOMMemoryPressureDurationSec = "5min";
      CPUWeight = 50;
    };
  };

  # Provide a bounded compressed swap device without consuming root disk space.
  zramSwap = {
    enable = true;
    memoryPercent = 25;
  };

  alcachofa.labSecrets.files."t3.env" = {
    env.BILLY_MEMORY_SECRET_PASSPHRASE = "magpie_t3_billy_memory";
    restartUnits = [ "t3.service" ];
  };

  systemd.services.t3 = {
    description = "T3 Code backend";
    wantedBy = [ "srv-t3.mount" ];
    after = [
      "network.target"
      "srv-t3.mount"
    ];
    bindsTo = [ "srv-t3.mount" ];
    unitConfig = {
      ConditionPathIsMountPoint = "/srv/t3";
      ConditionPathIsDirectory = "/srv/t3/home";
    };
    environment = {
      HOME = "/srv/t3/home";
      PATH = lib.mkForce "${lib.makeBinPath tools}:/run/current-system/sw/bin";
      inherit (config.environment.sessionVariables) NIX_LD NIX_LD_LIBRARY_PATH;
    };
    serviceConfig = {
      Slice = "system-t3.slice";
      # Keep T3 available before fourth delivers the first secret bundle.
      EnvironmentFile = "-${config.alcachofa.labSecrets.files."t3.env".path}";
      User = "t3";
      Group = "t3";
      WorkingDirectory = "/srv/t3/home";
      ExecStart = "${t3}/bin/t3 serve --mode web --host 127.0.0.1 --port 3773";
      Restart = "on-failure";
      RestartSec = 10;
      # Too low a MemoryHigh makes parallel threads thrash the disk that magpie
      # shares with partridge, rather than just slowing T3 down.
      MemoryHigh = "4G";
      MemoryMax = "5G";
      # Leaves one of magpie's four cores for chatting.
      CPUQuota = "300%";
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      InaccessiblePaths = [
        "-/srv/chatting"
        "-/var/lib/worker"
        "-/var/lib/handler"
      ];
      # Interactive startup can print pairing credentials.
      StandardOutput = "null";
      StandardError = "null";
    };
  };
}
