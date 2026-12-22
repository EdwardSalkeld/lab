{ pkgs, ... }:

{
  imports = [
    ./bitwarden-mirror.nix
    ./forgejo.nix
    ./firefly.nix
    ./grafana.nix
    ./hardware-configuration.nix
    ./exercise-tracker.nix
    ./family-tunnel.nix
    ./loki.nix
    ./linear-export.nix
    ./octopus-dl.nix
    ./network-arrivals.nix
    ./caaga.nix
    ./opnsense-exporter.nix
    ./postgres-backup.nix
    ./postgres-readonly.nix
    ./prometheus.nix
    ./reverse-proxy.nix
    ./router-syslog.nix
    ./scheduler-db.nix
    ./spend-ledger.nix
    ./city-list.nix
    ./homecloud.nix
    ./vaultwarden.nix
    ./mcm-db.nix
    ./web.nix
  ];

  networking.hostName = "partridge";
  networking.networkmanager.enable = true;
  networking.firewall.trustedInterfaces = [ "tailscale0" ];
  alcachofa.journalToLoki = {
    endpoint = "http://127.0.0.1:3100/loki/api/v1/push";
  };
  # Partridge is the subnet router and exit node: a generation that loses
  # either of these leaves it unreachable for a fix.
  alcachofa.remoteDeploy.postSwitchHealthchecks = [
    "tailscaled.service"
    "sshd.service"
  ];

  services.tailscale = {
    enable = true;
    openFirewall = true;
    # Make the home LAN reachable to tailnet devices when the route is later
    # approved in the tailnet policy. Advertise /23 rather than the LAN's /24:
    # a client already on 10.4.1.0/24 keeps its more-specific direct LAN route.
    #
    # Partridge also offers itself as an exit node so traffic from untrusted
    # networks egresses via home. Falcon stays an exit node too, as a fallback
    # for when home is unreachable.
    extraSetFlags = [
      "--advertise-routes=10.4.0.0/23"
      "--advertise-exit-node"
    ];
  };

  # A subnet router must be able to forward packets from tailscale0 to the LAN,
  # and an exit node must forward them on to the internet. Partridge has no
  # IPv6 upstream today, but --advertise-exit-node advertises ::/0 regardless,
  # so enable v6 forwarding rather than leave the kernel silently dropping it.
  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
  };

  fileSystems."/srv/code" = {
    device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1";
    fsType = "ext4";
  };

  fileSystems."/var/lib/postgresql" = {
    device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi2";
    fsType = "ext4";
  };

  services.postgresql = {
    enable = true;
    # Major upgrades require a manual pg_upgrade before this generation is activated.
    package = pkgs.postgresql_18;
  };

  # A switch normally stops a changed unit and starts it again afterwards, and
  # for these two that gap is unsafe: the stop waits for their dependents, and
  # if a timer starts a job that needs them meanwhile (network-arrivals runs
  # every minute), systemd cancels the stop. The unit then stays active and the
  # later start does nothing, so a PostgreSQL change is not applied, or the
  # databases and roles the app modules declare are never created. A restart is
  # a single job that cannot be cancelled that way. The restart-in-one-job
  # flake check finds other units in the same position.
  systemd.services.postgresql.stopIfChanged = false;
  systemd.services.postgresql-setup.stopIfChanged = false;

  services.prometheus.exporters.postgres = {
    enable = true;
    openFirewall = true;
    runAsLocalSuperUser = true;
  };

  users.users.edward.packages = with pkgs; [
    tree
  ];
  # Claude's key on Ed's gvm box, for checks after a deploy.
  users.users.edward.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH9JHi65HFJryreAg5I5ym0foxkLXaa1aKktSrJcpM6O claude-gvm"
  ];
  users.users.billy.extraGroups = [
    "wheel"
    "systemd-journal"
  ];
  environment.systemPackages = with pkgs; [
    git
    vim
    wget
  ];

  system.stateVersion = "25.11";
}
