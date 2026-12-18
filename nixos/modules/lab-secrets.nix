# Files of secrets that fourth pushes to the host over SSH: env files, or one
# secret as the whole file. The host only declares names; the values never
# pass through Nix or the store.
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
          content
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

  fileModule =
    { name, ... }:
    {
      options = {
        env = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "Environment variable name to the name of its secret in the store.";
        };
        content = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Name of a secret in the store to write as the whole file, for values that span lines, such as a private key. Set this or env, not both.";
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
        assertion = (file.env != { }) != (file.content != null);
        message = "alcachofa.labSecrets.files.${name} must set either env or content.";
      }
      {
        assertion = file.content == null || matches "[a-z][a-z0-9_]*" file.content;
        message = "alcachofa.labSecrets.files.${name}.content \"${toString file.content}\" must match ^[a-z][a-z0-9_]*$.";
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
      description = "Files fourth writes under ${dir}, keyed by file name.";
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
    environment.systemPackages = [ receiver ];

    # Kept apart from fourth's deploy key: that key cannot push secrets and
    # this one cannot switch the system.
    users.users.root.openssh.authorizedKeys.keys = map (
      key: ''restrict,command="${receiver}/bin/lab-secrets-receive" ${key}''
    ) cfg.authorizedKeys;

    alcachofa.shellScripts = [ receiver ];
  };
}
