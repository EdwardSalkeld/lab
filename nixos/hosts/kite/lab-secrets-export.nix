# Keeps the nightly export of the secrets store that fourth encrypts and sends
# (docs/lab-secrets.md). fourth's secrets key may only run the writer, as a
# user of its own that can write nothing but the export directory.
{
  config,
  pkgs,
  ...
}:

let
  user = "lab-secrets-export";
  # Under /data/full, so the weekly restic job and Fourth's local copy carry
  # it with the rest of the disk.
  directory = "/data/full/lab-secrets-export";
  writer = pkgs.writeShellScriptBin "lab-secrets-store-export" ''
    exec ${pkgs.python3}/bin/python3 -I ${../../../tools/lab-secrets/store_export.py} \
      --dir ${directory} --keep 60
  '';
in
{
  users.groups.${user} = { };
  users.users.${user} = {
    isSystemUser = true;
    group = user;
    # sshd runs a forced command through the login shell, which nologin refuses.
    useDefaultShell = true;
    openssh.authorizedKeys.keys = map (
      key: ''restrict,command="${writer}/bin/lab-secrets-store-export" ${key}''
    ) config.alcachofa.labSecrets.authorizedKeys;
  };
  # Fourth reads /data as edward, and logs an rsync error for anything it
  # cannot open.
  users.users.edward.extraGroups = [ user ];

  # A unit rather than tmpfiles, which would create the directory on the root
  # filesystem if /data were not mounted.
  systemd.services.lab-secrets-export-directory = {
    description = "Create the directory for fourth's secrets store exports";
    wantedBy = [ "multi-user.target" ];
    unitConfig.RequiresMountsFor = [ "/data" ];
    unitConfig.AssertPathIsMountPoint = "/data";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/install -d -o ${user} -g ${user} -m 2750 ${directory}";
    };
  };
}
