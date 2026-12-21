{ config, pkgs, ... }:

let
  user = "opnsense-exporter";
  group = user;
  exporter = pkgs.callPackage ./pkgs/opnsense-exporter.nix { };
  listenAddr = "127.0.0.1:8080";
  opnsenseAddress = "10.4.1.1";
in
{
  alcachofa.labSecrets.files."opnsense-exporter.env" = {
    env = {
      OPNSENSE_EXPORTER_OPS_API_KEY = "partridge_opnsense_api_key";
      OPNSENSE_EXPORTER_OPS_API_SECRET = "partridge_opnsense_api_secret";
    };
    owner = user;
    inherit group;
    restartUnits = [ "opnsense-exporter.service" ];
  };

  users.groups.${group} = { };
  users.users.${user} = {
    isSystemUser = true;
    inherit group;
  };

  systemd.services.opnsense-exporter = {
    description = "Prometheus exporter for OPNsense";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = {
      OPNSENSE_EXPORTER_OPS_API = opnsenseAddress;
      OPNSENSE_EXPORTER_OPS_PROTOCOL = "https";
      # OPNsense serves its API behind a self-signed cert.
      OPNSENSE_EXPORTER_OPS_INSECURE = "true";
      OPNSENSE_EXPORTER_INSTANCE_LABEL = "opnsense";
    };
    serviceConfig = {
      User = user;
      Group = group;
      EnvironmentFile = config.alcachofa.labSecrets.files."opnsense-exporter.env".path;
      # Disable collectors for services not running here (avoids noisy errors).
      # The live service inventory has dnsmasq and no Kea service. Do not query
      # unused Kea APIs or grant privileges just to suppress their 403 responses.
      ExecStart = "${exporter}/bin/opnsense-exporter --web.listen-address=${listenAddr} --exporter.disable-wireguard --exporter.disable-ipsec --exporter.disable-openvpn --exporter.disable-unbound --exporter.disable-kea-dhcpv4 --exporter.disable-kea-dhcpv6";
      Restart = "on-failure";
      RestartSec = "10s";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
    };
  };
}
