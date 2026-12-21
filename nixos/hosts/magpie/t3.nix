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
    pkgs.uv
    pkgs.ruff
    pkgs.pyright
    pkgs.nixfmt
    pkgs.shellcheck
    pkgs.actionlint
    pkgs.forgejo-cli
    pkgs.terraform
    pkgs.dig
    pkgs.fd
    pkgs.just
  ];
in
{
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "claude-code"
      "terraform"
    ];

  environment.etc."t3-agent".source = ./agent;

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
    # Run as t3 only after its data disk and home are available.
    preStart = ''
      ${pkgs.python314}/bin/python3 -I ${./install-agent.py}
    '';
    serviceConfig = {
      User = "t3";
      Group = "t3";
      WorkingDirectory = "/srv/t3/home";
      ExecStart = "${t3}/bin/t3 serve --mode web --host 127.0.0.1 --port 3773";
      Restart = "on-failure";
      RestartSec = 10;
      MemoryHigh = "2500M";
      MemoryMax = "3G";
      CPUWeight = 50;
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
