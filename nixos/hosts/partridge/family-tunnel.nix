{ config, pkgs, ... }:

let
  helloWorld = pkgs.writeTextDir "index.html" ''
    <!doctype html>
    <html lang="en">
      <head><meta charset="utf-8"><title>Family tunnel test</title></head>
      <body><h1>Hello from Partridge</h1><p>The family tunnel is working.</p></body>
    </html>
  '';
in
{
  alcachofa.labSecrets.files."family-tunnel-token" = {
    content = "partridge_family_tunnel_token";
    restartUnits = [ "family-tunnel.service" ];
  };

  # Temporary origin for the first stage. It is only reachable on loopback.
  systemd.services.family-tunnel-hello = {
    description = "Temporary family tunnel hello-world origin";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.python314}/bin/python3 -m http.server 8787 --bind 127.0.0.1 --directory ${helloWorld}";
      DynamicUser = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = [ "AF_INET" ];
      Restart = "on-failure";
    };
  };

  # The token file is root-only and outside the Nix store. Pass it through
  # systemd's credential directory to the connector.
  systemd.services.family-tunnel = {
    description = "Cloudflare Tunnel connector for family.salkeld.net";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "family-tunnel-hello.service"
    ];
    wants = [
      "network-online.target"
      "family-tunnel-hello.service"
    ];
    serviceConfig = {
      # --post-quantum refuses a classical key exchange instead of falling
      # back to one. It also pins the transport to QUIC (UDP 7844 outbound).
      ExecStart = "${pkgs.cloudflared}/bin/cloudflared tunnel run --post-quantum --token-file \${CREDENTIALS_DIRECTORY}/tunnel-token";
      LoadCredential = "tunnel-token:${config.alcachofa.labSecrets.files."family-tunnel-token".path}";
      DynamicUser = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      Restart = "always";
      RestartSec = "10s";
    };
  };
}
