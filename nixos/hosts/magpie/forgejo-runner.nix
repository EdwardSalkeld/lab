{
  config,
  pkgs,
  ...
}:

# Docker-mode Forgejo Actions runner, co-located on magpie. magpie is the "dev"
# host and sits 99% idle inside its 8 GB envelope, so in-house CI for private
# repos (moving off GitHub onto partridge's Forgejo) lives in that slack rather
# than in a new VM — nothing changes at the Proxmox level.
#
# Isolation: the upstream module runs the runner as a DynamicUser ("gitea-runner")
# and adds *only* that user to the `docker` group. The chatting service users
# (bbmb/handler/worker) and billy are deliberately left out, so no part of the
# chatting runtime can reach the Docker socket (which is effectively root).
#
# ── Finishing the setup (one-time, in this order) ────────────────────────────
#   1. terraform apply  → attaches the 30 GB scsi2 CI disk to magpie.
#   2. On magpie, format it and label it `dockerdata` (identify the new blank
#      disk with `lsblk`; it is the one with no filesystem):
#        sudo mkfs.ext4 -L dockerdata /dev/sdX
#   3. In Forgejo (code.alcachofa.faith) → Site admin → Actions → Runners →
#      "Create new runner", copy the registration token.
#   4. Put it in the secrets store as magpie_forgejo_runner_token.
#   5. Merge → the deploy mounts /var/lib/docker on the CI disk, starts Docker,
#      and the runner registers itself against Forgejo.

{
  config = {
    # Docker exists solely to back the runner. Its data-root, /var/lib/docker,
    # is mounted on the dedicated magpie-ci disk (hardware-configuration.nix) so
    # CI image/layer churn stays off magpie's OS root.
    virtualisation.docker.enable = true;
    # 26.05's default docker package is flagged unmaintained/EOL, which fails
    # evaluation; pin the maintained line instead of whitelisting a stale one.
    virtualisation.docker.package = pkgs.docker_29;

    # The module takes the registration token as an env file (TOKEN=...). It
    # is read only when the runner registers, so a new one needs no restart.
    alcachofa.labSecrets.files."forgejo-runner.env".env.TOKEN = "magpie_forgejo_runner_token";

    services.gitea-actions-runner = {
      # forgejo-runner is the Forgejo-native fork; it ships an `act_runner`
      # symlink, which the upstream NixOS module invokes.
      package = pkgs.forgejo-runner;
      instances.magpie = {
        enable = true;
        name = "magpie";
        url = "https://code.alcachofa.faith";
        tokenFile = config.alcachofa.labSecrets.files."forgejo-runner.env".path;
        # Map the runs-on labels private repos will use onto Docker images. The
        # node images bundle bash/git/nodejs, which most actions assume. The
        # runner re-registers automatically when these change; tune per project.
        labels = [
          "ubuntu-latest:docker://node:22-bookworm"
          "ubuntu-22.04:docker://node:22-bookworm"
          "docker:docker://node:22-bookworm"
        ];
      };
    };
  };
}
