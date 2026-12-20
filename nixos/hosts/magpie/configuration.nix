{ pkgs, codexPackage, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./chatting.nix
    ./chatting-config.nix
    ./chatting-secrets.nix
    ./forgejo-runner.nix
    ./t3.nix
    ./t3-bootstrap.nix
    ./web.nix
  ];

  networking.hostName = "magpie";
  networking.networkmanager.enable = true;

  # Magpie's root disk fills quickly with Nix build/store churn from the
  # worker. Remove every unreachable store path at the daily run rather than
  # retaining it for 14 days; only live generations and paths remain.
  nix.gc = {
    dates = "daily";
    options = "-d";
  };

  # The worker can create several GiB of dead build outputs between daily GC
  # runs. Check frequently, but only collect when root has crossed the
  # 85% high-water mark, preserving useful build cache while keeping headroom
  # proportional to the root filesystem's size.
  systemd.services.nix-gc-on-root-pressure = {
    description = "Collect unreachable Nix paths when Magpie root is under pressure";
    path = with pkgs; [
      coreutils
      gawk
      nix
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      root_usage="$(df -P / | awk 'NR == 2 { sub(/%$/, "", $5); print $5 }')"

      if [ "$root_usage" -lt 85 ]; then
        echo "root usage is ''${root_usage}%; below the 85% Nix GC threshold"
        exit 0
      fi

      echo "root usage is ''${root_usage}%; collecting unreachable Nix paths"
      nix-collect-garbage -d
    '';
  };

  systemd.timers.nix-gc-on-root-pressure = {
    description = "Check Magpie root usage for Nix GC pressure collection";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
      RandomizedDelaySec = "2m";
      Unit = "nix-gc-on-root-pressure.service";
    };
  };

  systemd.services.chatting-tool-cache-cleanup = {
    description = "Prune worker tool caches overnight";
    path = with pkgs; [
      coreutils
      findutils
      go
      nodejs
      procps
      uv
    ];
    serviceConfig = {
      Type = "oneshot";
      User = "worker";
      Group = "worker";
      Environment = "HOME=/var/lib/worker";
    };
    script = ''
      echo "Cache sizes before cleanup:"
      du -sh /var/lib/worker/.cache/uv /var/lib/worker/.cache/go-build /var/lib/worker/go/pkg/mod /var/lib/worker/.npm /var/lib/worker/.cache/ms-playwright 2>/dev/null || true
      uv cache prune
      npm cache verify
      # Rebuildable Go caches are cleared if they exceed their budgets.
      size_kb() { if [ -d "$1" ]; then du -sk "$1" | cut -f1; else echo 0; fi; }
      if [ "$(size_kb /var/lib/worker/.cache/uv)" -gt 2097152 ]; then uv cache clean; fi
      if [ "$(size_kb /var/lib/worker/.npm)" -gt 1048576 ]; then npm cache clean --force; fi
      if [ "$(size_kb /var/lib/worker/.cache/go-build)" -gt 1048576 ]; then go clean -cache; fi
      if [ "$(size_kb /var/lib/worker/go/pkg/mod)" -gt 2097152 ]; then go clean -modcache; fi
      echo "Cache sizes after cleanup:"
      du -sh /var/lib/worker/.cache/uv /var/lib/worker/.cache/go-build /var/lib/worker/go/pkg/mod /var/lib/worker/.npm /var/lib/worker/.cache/ms-playwright 2>/dev/null || true
    '';
  };
  systemd.timers.chatting-tool-cache-cleanup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 03:30:00";
      Persistent = false;
      RandomizedDelaySec = "10m";
    };
  };

  # The chatting ports carry no auth, so nothing reaches them from the network:
  # nginx proxies each one from localhost, and the tailnet interface is no
  # longer blanket-trusted. SSH, node exporter and nginx stay reachable because
  # their own modules open them globally.

  services.tailscale = {
    enable = true;
    openFirewall = true;
  };

  # Let repo-pinned generic Linux tool binaries run on NixOS. This keeps
  # commands like `npm run lint` working when a project depends on a prebuilt
  # glibc-linked CLI such as Biome.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc.lib
      zlib
      openssl
    ];
  };

  # A deploy must leave the chatting split runtime running; if any of these are
  # down after a switch, the remote-deploy wrapper rolls back and, failing that,
  # starts them, so a bad or half-applied switch can't silently down chatting.
  alcachofa.remoteDeploy.postSwitchHealthchecks = [
    "chatting-bbmb.service"
    "chatting-handler.service"
    "chatting-worker.service"
  ];
  # Type=simple can be active while the worker is still opening supervisor
  # sockets. Check the API that starts only after supervisor discovery.
  alcachofa.remoteDeploy.postSwitchHttpChecks = [
    "http://127.0.0.1:9465/api/items"
    "http://127.0.0.1:9464/metrics"
    "http://127.0.0.1:9877/metrics"
  ];

  users.users.edward = {
    extraGroups = [
      "networkmanager"
      "systemd-journal"
      "wheel"
    ];
    packages = [
      codexPackage
      pkgs.tree
    ];
  };

  users.users.billy.extraGroups = [
    "systemd-journal"
  ];

  users.users.bbmb = {
    isSystemUser = true;
    group = "bbmb";
  };

  users.users.handler = {
    isSystemUser = true;
    group = "handler";
    extraGroups = [ "chatting-attachments" ];
  };

  users.users.worker = {
    isSystemUser = true;
    group = "worker";
    extraGroups = [ "chatting-attachments" ];
  };

  users.groups.bbmb = { };
  users.groups.handler = { };
  users.groups.worker = { };
  users.groups.chatting-attachments = { };

  systemd.tmpfiles.rules = [
    "d /srv/chatting 0755 root root -"
    "d /srv/chatting/repo 0755 root root -"
    "d /srv/chatting/workspace 0750 worker worker -"
    # The backing directory lives on the workspace disk and is bind-mounted
    # at /srv/chatting/workspaces for per-item workspaces.
    "d /srv/chatting/workspace/workspaces 0750 worker worker -"
    "d /srv/chatting/workspaces 0750 worker worker -"
    # Shared drop point for Telegram attachments: the handler downloads into
    # it, the worker (a different OS user) reads them back. 0755 so the worker
    # can traverse; handler owns it so it can write. Pre-created here rather
    # than left to the handler's runtime MkdirAll, whose 0700 (UMask=0077)
    # would lock the worker out.
    "d /srv/chatting/attachments 0755 handler handler -"
    # Outbound copies are group-readable by the handler, without exposing
    # private per-item workspaces. Remove abandoned copies after one day.
    "d /srv/chatting/outbound-attachments 2770 worker chatting-attachments 1d"
    "d /etc/chatting 0755 root root -"
    "d /var/lib/bbmb 0750 bbmb bbmb -"
    "d /var/lib/handler 0700 handler handler -"
    "d /var/lib/worker 0700 worker worker -"
    "d /var/lib/worker/.codex 0700 worker worker -"
    # Keep worker auth/session state in /var/lib/worker/.codex, but source the
    # model/defaults file from the declarative /etc/chatting render.
    "L+ /var/lib/worker/.codex/config.toml - - - - /etc/chatting/codex-config.toml"
  ];

  environment.systemPackages = with pkgs; [
    bubblewrap
    cacert
    curl
    gcc
    git
    gh
    go
    gnumake
    htop
    # Local MPD client for Billy's radio operator work. It connects to Kite's
    # MPD over the network, without an interactive SSH session there.
    mpc
    nodejs
    ripgrep
    rsync
    sqlite
    tmux
    tree
    vim
  ];

  system.stateVersion = "25.11";
}
