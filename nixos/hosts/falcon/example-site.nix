# A demo of a site for someone's photographs, paintings and writing. EmDash
# serves it and its admin from one Node process, with SQLite here and images in
# R2. Nothing backs it up yet: do not keep real content in it.
{
  config,
  exampleSitePackage,
  lib,
  ...
}:

let
  user = "example-site";
  domain = "example.salkeld.net";
  port = 4321;
  secrets = config.alcachofa.labSecrets.files;
in
{
  alcachofa.labSecrets.files = {
    # EMDASH_ENCRYPTION_KEY, S3_ENDPOINT, S3_ACCESS_KEY_ID and
    # S3_SECRET_ACCESS_KEY. It belongs to root because the service's user does
    # not exist until the first switch.
    "example-site.env" = {
      content = "falcon_example_site_env";
      restartUnits = [ "example-site.service" ];
    };
    "example-site.htpasswd" = {
      content = "falcon_example_site_htpasswd";
      owner = "nginx";
    };
  };

  users.groups.${user} = { };
  users.users.${user} = {
    isSystemUser = true;
    group = user;
  };

  systemd.services.example-site = {
    description = "Example site";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = {
      HOST = "127.0.0.1";
      PORT = toString port;
      EMDASH_SITE_URL = "https://${domain}";
      S3_BUCKET = "example-site-media";
      # Otherwise the SDK signs a checksum of an empty body into the URLs that
      # browsers upload to.
      AWS_REQUEST_CHECKSUM_CALCULATION = "WHEN_REQUIRED";
    };
    serviceConfig = {
      User = user;
      Group = user;
      EnvironmentFile = secrets."example-site.env".path;
      ExecStart = lib.getExe exampleSitePackage;
      # The site keeps its database and sessions in its working directory.
      StateDirectory = user;
      StateDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/${user}";
      # Falcon has no swap, and FreshRSS and the proxies share its memory.
      MemoryMax = "1G";
      # The internet can reach this, so it must not be a way into the tailnet.
      # Allow wins over deny; 100.100.100.100 is Tailscale's DNS resolver.
      IPAddressAllow = [
        "localhost"
        "100.100.100.100/32"
      ];
      IPAddressDeny = [
        "10.0.0.0/8"
        "100.64.0.0/10"
        "169.254.0.0/16"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "fc00::/7"
        "fe80::/10"
      ];
      CapabilityBoundingSet = "";
      LockPersonality = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectProc = "invisible";
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [ "@system-service" ];
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  services.nginx.virtualHosts.${domain} = {
    enableACME = true;
    forceSSL = true;
    # Whoever finishes EmDash's setup page first becomes its administrator, so
    # the whole site stays behind a password for now.
    basicAuthFile = secrets."example-site.htpasswd".path;
    # See webhooks.nix.
    extraConfig = ''
      add_header Strict-Transport-Security "max-age=31536000" always;
    '';
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString port}";
      extraConfig = ''
        # New images go straight to R2, but edited ones come through here.
        client_max_body_size 51m;
        # The password above is not one of EmDash's own tokens.
        proxy_set_header Authorization "";
      '';
    };
  };

  alcachofa.remoteDeploy.postSwitchHealthchecks = [ "example-site.service" ];
}
