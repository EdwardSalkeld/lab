# Gives each host a post-quantum hybrid age identity (age1pq1 recipient) for
# sops-nix, alongside the identity sops-nix derives from the SSH host key.
# docs/sops-hybrid-keys.md is the runbook.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.sops;
  keyFile = "/var/lib/sops-nix/key.txt";
  keyDir = builtins.dirOf keyFile;
  regularSecrets = lib.filterAttrs (_: secret: !secret.neededForUsers) cfg.secrets;
  usersSecrets = lib.filterAttrs (_: secret: secret.neededForUsers) cfg.secrets;
  # sops-nix picks the users-secrets unit from these, not from
  # useSystemdActivation.
  sysusersOrUserborn =
    (options.systemd ? sysusers && config.systemd.sysusers.enable)
    || (options.services ? userborn && config.services.userborn.enable);
in
lib.mkIf (cfg.secrets != { }) {
  assertions = [
    {
      # The key is made by an activation script; the systemd unit sops-nix
      # uses instead would not wait for it.
      assertion = !cfg.useSystemdActivation && !sysusersOrUserborn;
      message = "nixos/modules/sops-hybrid-key.nix only supports sops-nix activation scripts (no useSystemdActivation, sysusers or userborn).";
    }
    {
      # sops.age.generateKey makes a classic X25519 key at the same path.
      assertion = !cfg.age.generateKey;
      message = "nixos/modules/sops-hybrid-key.nix makes the age key; leave sops.age.generateKey off.";
    }
  ];

  # sops.age.sshKeyPaths keeps its default, so sops-nix still tries the SSH
  # host key too and files encrypted to either recipient decrypt.
  sops.age.keyFile = keyFile;

  environment.systemPackages = [ pkgs.age ];

  system.activationScripts = {
    # sops-install-secrets refuses to run at all when keyFile is missing, so
    # the key is written whole (temp file, then rename) and never replaced.
    # -pq is explicit because age 1.3 still makes classic keys by default.
    sops-hybrid-key = lib.stringAfter [ "specialfs" ] ''
      if [[ ! -e ${keyFile} ]]; then
        install -d -m 0700 -o root -g root ${keyDir}
        sopsHybridKeyTmp=$(mktemp -u ${keyDir}/.key.txt.XXXXXX)
        if ${pkgs.age}/bin/age-keygen -pq -o "$sopsHybridKeyTmp"; then
          mv -n "$sopsHybridKeyTmp" ${keyFile}
        fi
        rm -f "$sopsHybridKeyTmp"
      fi
      if [[ -e ${keyFile} ]]; then
        chown root:root ${keyFile}
        chmod 0600 ${keyFile}
      fi
    '';
    # Guarded like sops-nix's own definitions, so a deps-only entry without
    # text never appears and the assertion above reports the problem.
    setupSecrets = lib.mkIf (regularSecrets != { } && !cfg.useSystemdActivation) {
      deps = [ "sops-hybrid-key" ];
    };
    setupSecretsForUsers = lib.mkIf (usersSecrets != { } && !sysusersOrUserborn) {
      deps = [ "sops-hybrid-key" ];
    };
  };
}
