{
  config,
  pkgs,
  lib,
  ...
}:

# Docker-mode Forgejo Actions runner, co-located on magpie. magpie is the "dev"
# host and sits 99% idle inside its 8 GB envelope, so in-house CI for private
# repos (moving off GitHub onto partridge's Forgejo) lives in that slack rather
# than in a new VM — nothing changes at the Proxmox level.
#
# Isolation: the upstream module runs the runner as a DynamicUser
# and adds *only* that user to the `docker` group. The chatting service users
# (bbmb/handler/worker) and billy are deliberately left out, so no part of the
# chatting runtime can reach the Docker socket (which is effectively root).
#
# ── Finishing the setup (one-time, in this order) ────────────────────────────
#   1. terraform apply  → attaches the 30 GB scsi2 CI disk to magpie.
#   2. On magpie, format it and label it `dockerdata` (identify the new blank
#      disk with `lsblk`; it is the one with no filesystem):
#        sudo mkfs.ext4 -L dockerdata /dev/sdX
#   3. Existing installations reuse the registered identity below. On a fresh
#      machine, provision /var/lib/gitea-runner/magpie/.runner as root (0600)
#      with the UUID and token from Forgejo's Create new runner screen, in JSON
#      fields "uuid" and "token". A registration token cannot be used here.

let
  runner = config.services.forgejo-runner;
  runtime = "/run/forgejo-runner-magpie";
in
{
  config = {
    virtualisation.docker.enable = true;
    virtualisation.docker.package = pkgs.docker_29;

    services.forgejo-runner.instances.magpie = {
      enable = true;
      settings = {
        server.connections.default = {
          url = "https://code.alcachofa.faith";
          uuid = "@runnerUUID@";
          token_url = "file:${runtime}/token";
        };
        runner.labels = [
          "ubuntu-latest:docker://node:22-bookworm"
          "ubuntu-22.04:docker://node:22-bookworm"
          "docker:docker://node:22-bookworm"
        ];
      };
    };

    # The old Gitea module registered once and kept both fields in .runner.
    # Forgejo accepts a token file but has no uuid_url. Substitute the UUID
    # into the module's generated config in the private runtime directory.
    systemd.services.forgejo-runner-magpie = {
      serviceConfig = {
        LoadCredential = [ "registration:/var/lib/gitea-runner/magpie/.runner" ];
        RuntimeDirectory = "forgejo-runner-magpie";
        RuntimeDirectoryMode = "0700";
        ExecStart = lib.mkForce "${lib.getExe runner.package} daemon --config ${runtime}/config.yaml";
      };
      preStart = ''
        umask 077
        registration="$CREDENTIALS_DIRECTORY/registration"
        uuid=$(${lib.getExe pkgs.jq} -er '.uuid | strings | select(test("^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$"))' "$registration")
        ${lib.getExe pkgs.jq} -erj '.token | strings | select(length > 0)' "$registration" > "$RUNTIME_DIRECTORY/token"
        ${lib.getExe pkgs.gnused} "s/@runnerUUID@/$uuid/" ${runner.instances.magpie.configFile} > "$RUNTIME_DIRECTORY/config.yaml"
      '';
    };
  };
}
