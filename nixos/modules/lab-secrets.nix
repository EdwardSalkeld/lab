# Env files of secrets that fourth pushes to the host over SSH. The host only
# declares names; the values never pass through Nix or the store.
# docs/lab-secrets.md describes the bundle and nixos/secrets-manifest.json.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.alcachofa.labSecrets;
  dir = "/var/lib/lab-secrets";
  matches = regex: value: builtins.match regex value != null;

  # Names only. It lands in the public cache with the rest of the closure.
  # The receiver reads it from a built system, so fourth can push the secrets
  # of a system before the host switches to it.
  spec = pkgs.writeText "lab-secrets-spec.json" (
    builtins.toJSON {
      files = lib.mapAttrs (_: file: {
        inherit (file)
          env
          owner
          group
          mode
          restartUnits
          ;
      }) cfg.files;
    }
  );
  receiver = pkgs.writeShellScriptBin "lab-secrets-receive" ''
    exec ${pkgs.python3}/bin/python3 -I ${../../tools/lab-secrets/receive.py} \
      --hostname ${lib.escapeShellArg config.networking.hostName}
  '';

  # A host that stops declaring its last file gets no more pushes, so the
  # switch, not the receiver, is what removes files the system no longer
  # declares. The glob skips dotfiles, which are the receiver's temp files.
  cleanup = pkgs.writeShellScript "lab-secrets-cleanup" ''
    shopt -s nullglob
    for path in ${dir}/*; do
      [[ -f $path && ! -L $path ]] || continue
      # "/" cannot be a file name; it keeps the pattern list non-empty.
      case ''${path##*/} in
        ${
          lib.concatMapStringsSep " | " lib.escapeShellArg (builtins.attrNames cfg.files ++ [ "/" ])
        }) ;;
        *)
          rm -f -- "$path"
          echo "lab-secrets: removed ''${path##*/}, which this system does not declare"
          ;;
      esac
    done
  '';

  fileModule =
    { name, ... }:
    {
      options = {
        env = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          description = "Environment variable name to the name of its secret in the store.";
        };
        owner = lib.mkOption {
          type = lib.types.str;
          default = "root";
        };
        group = lib.mkOption {
          type = lib.types.str;
          default = "root";
        };
        mode = lib.mkOption {
          type = lib.types.str;
          default = "0400";
        };
        restartUnits = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Units to try-restart when the file is rewritten.";
        };
        path = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${dir}/${name}";
          description = "Where the file is written, for consumers to reference.";
        };
      };
    };

  fileAssertions =
    name: file:
    [
      {
        assertion = matches "[a-z0-9][a-z0-9.-]*" name;
        message = "alcachofa.labSecrets.files: \"${name}\" must match ^[a-z0-9][a-z0-9.-]*$.";
      }
      {
        assertion = file.env != { };
        message = "alcachofa.labSecrets.files.${name}.env must name at least one variable.";
      }
      {
        assertion = matches "0[0-7]{3}" file.mode;
        message = "alcachofa.labSecrets.files.${name}.mode must match ^0[0-7]{3}$.";
      }
    ]
    ++ lib.mapAttrsToList (var: key: {
      assertion = matches "[A-Z_][A-Z0-9_]*" var && matches "[a-z][a-z0-9_]*" key;
      message = "alcachofa.labSecrets.files.${name}.env: \"${var}\" must match ^[A-Z_][A-Z0-9_]*$ and its key \"${key}\" ^[a-z][a-z0-9_]*$.";
    }) file.env;
in
{
  options.alcachofa.labSecrets = {
    files = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule fileModule);
      default = { };
      description = "Env files fourth writes under ${dir}, keyed by file name.";
    };
    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # From /var/lib/lab-secrets/creds/secrets_ed25519.pub on fourth.
      default = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFuAwgYc8dp9HdJ/DHjr8j7ICpx+ASSkrI6iru+F23OV fourth-secrets"
      ];
      description = "Keys that may run only the secrets receiver as root.";
    };
  };

  config = {
    assertions =
      lib.concatLists (lib.mapAttrsToList fileAssertions cfg.files)
      # A key carrying its own options would make a line sshd cannot parse.
      ++ map (key: {
        assertion = matches "(ssh-|ecdsa-|sk-)[^ ]+ [^ ]+.*" key;
        message = "alcachofa.labSecrets.authorizedKeys: each entry must be a bare public key starting with its type.";
      }) cfg.authorizedKeys;

    # 0711 lets a service open its own file by path without listing the others.
    systemd.tmpfiles.settings."10-lab-secrets".${dir}.d = {
      user = "root";
      group = "root";
      mode = "0711";
    };

    environment.etc."lab-secrets/spec.json".source = spec;

    # Under the receiver's lock, so it never races a push that is writing.
    # A push that holds the lock too long only delays the cleanup to the next
    # activation; it must not fail the switch.
    system.activationScripts.labSecretsCleanup.text = ''
      if [[ -d ${dir} ]]; then
        ${pkgs.util-linux}/bin/flock --wait 60 ${dir} ${cleanup} \
          || echo "lab-secrets: cleanup skipped (lock busy or cleanup failed)" >&2
      fi
    '';

    environment.systemPackages = [ receiver ];

    # Kept apart from fourth's deploy key: that key cannot push secrets and
    # this one cannot switch the system.
    users.users.root.openssh.authorizedKeys.keys = map (
      key: ''restrict,command="${receiver}/bin/lab-secrets-receive" ${key}''
    ) cfg.authorizedKeys;

    alcachofa.shellScripts = [
      receiver
      cleanup
    ];
  };
}
