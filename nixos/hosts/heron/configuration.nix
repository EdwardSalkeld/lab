{
  config,
  lib,
  pkgs,
  codexPackage,
  ...
}:
let
  t3 = pkgs.callPackage ../../../pkgs/t3 { };
in
{
  imports = [ ./hardware-configuration.nix ];
  networking.hostName = "heron";
  system.stateVersion = "26.05";
  programs.nix-ld.enable = true;
  services.openssh.settings.PasswordAuthentication = false;
  users.users.t3 = {
    isNormalUser = true;
    homeMode = "0700";
    openssh.authorizedKeys.keys = config.users.users.edward.openssh.authorizedKeys.keys;
  };
  environment.systemPackages = [
    t3
    codexPackage
    pkgs.gh
    pkgs.nodejs
    pkgs.uv
  ];
  systemd.services.t3 = {
    description = "T3 Code backend";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    environment = {
      HOME = "/home/t3";
      PATH = lib.mkForce "/run/current-system/sw/bin";
      inherit (config.environment.sessionVariables) NIX_LD NIX_LD_LIBRARY_PATH;
    };
    serviceConfig = {
      User = "t3";
      WorkingDirectory = "/home/t3";
      ExecStart = "${t3}/bin/t3 serve --host 127.0.0.1 --port 3773";
      Restart = "on-failure";
      RestartSec = 10;
      UMask = "0077";
      NoNewPrivileges = true;
      # Interactive startup can print a pairing URL.
      StandardOutput = "null";
      StandardError = "null";
    };
  };
  alcachofa.remoteDeploy.postSwitchHealthchecks = [ "t3.service" ];
}
