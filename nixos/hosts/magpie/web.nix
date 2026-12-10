# TLS front end for the chatting UIs. The handler shares its port with
# /metrics, so there is no separate vhost for the metrics.
{ config, lib, ... }:

let
  workerDomain = "chatting-worker.alcachofa.faith";
  handlerDomain = "chatting-handler.alcachofa.faith";
  bbmbDomain = "chatting-bbmb.alcachofa.faith";
  platformDomain = "chatting.alcachofa.faith";
  hostDomain = "magpie.int.alcachofa.faith";
  # The names the chatting sites had under int.alcachofa.faith. Each is still
  # served while callers move. The certificate keeps its original name so
  # nginx goes on serving the existing one until the reissued one arrives.
  formerWorkerDomain = "chatting-worker.int.alcachofa.faith";
  formerHandlerDomain = "chatting-handler.int.alcachofa.faith";
  formerBbmbDomain = "chatting-bbmb.int.alcachofa.faith";
  formerPlatformDomain = "chatting.int.alcachofa.faith";
  certHost = formerWorkerDomain;
  hooksDomain = "hooks.alcachofa.faith";
in
{
  imports = [ ../../modules/web-tls.nix ];

  alcachofa.webTls.cloudflareTokenSopsFile = ./secrets/acme-cloudflare.yaml;

  # 80 carries the forceSSL redirect only; DNS-01 never needs it inbound.
  networking.firewall.allowedTCPPorts = [
    80
    443
  ];

  security.acme = {
    acceptTerms = true;
    defaults.email = "edsalkeld@fastmail.com";
    certs.${certHost} = {
      dnsProvider = "cloudflare";
      environmentFile = config.sops.templates."acme-cloudflare.env".path;
      extraDomainNames = [
        workerDomain
        handlerDomain
        formerHandlerDomain
        bbmbDomain
        formerBbmbDomain
        platformDomain
        formerPlatformDomain
        hostDomain
        hooksDomain
      ];
      group = "nginx";
    };
  };

  services.nginx = {
    enable = true;
    recommendedGzipSettings = true;
    recommendedOptimisation = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;

    virtualHosts = {
      ${hooksDomain} = {
        forceSSL = true;
        useACMEHost = certHost;
        extraConfig = ''
          client_max_body_size 64k;
          client_body_timeout 10s;
          access_log off;
        '';
        locations = {
          "/".return = "404";
        }
        // lib.genAttrs [ "= /webhooks/test" "= /webhooks/github" ] (_: {
          proxyPass = "http://127.0.0.1:9468";
          extraConfig = ''
            if ($request_method != POST) { return 405; }
            proxy_connect_timeout 5s;
            proxy_read_timeout 15s;
            proxy_send_timeout 15s;
            proxy_next_upstream off;
          '';
        });
      };
      ${workerDomain} = {
        serverAliases = [ formerWorkerDomain ];
        forceSSL = true;
        useACMEHost = certHost;
        locations."/".proxyPass = "http://127.0.0.1:9465";
        locations."= /internal/secret-file".return = "404";
      };

      ${handlerDomain} = {
        serverAliases = [ formerHandlerDomain ];
        forceSSL = true;
        useACMEHost = certHost;
        locations."/".proxyPass = "http://127.0.0.1:9464";
        # Capability URLs are only served via the platform, never logged here.
        locations."^~ /secrets/" = {
          return = "404";
          extraConfig = ''
            access_log off;
            error_log /dev/null crit;
          '';
        };
      };

      # The platform UI has no auth, so only LAN and tailnet clients get in.
      # Its write guard compares Origin with Host, which works because
      # recommendedProxySettings passes Host through.
      ${platformDomain} = {
        serverAliases = [ formerPlatformDomain ];
        forceSSL = true;
        useACMEHost = certHost;
        locations."/" = {
          proxyPass = "http://127.0.0.1:9466";
          extraConfig = ''
            allow 10.4.0.0/23;
            allow 100.64.0.0/10;
            allow fd7a:115c:a1e0::/48;
            deny all;
          '';
        };
        locations."^~ /secrets/" = {
          proxyPass = "http://127.0.0.1:9466";
          extraConfig = ''
            allow 10.4.0.0/23;
            allow 100.64.0.0/10;
            allow fd7a:115c:a1e0::/48;
            deny all;
            access_log off;
            error_log /dev/null crit;
          '';
        };
      };

      # Metrics only, no UI. It exists so Prometheus has an HTTPS target and
      # the broker's own port can stay off the network entirely.
      ${bbmbDomain} = {
        serverAliases = [ formerBbmbDomain ];
        forceSSL = true;
        useACMEHost = certHost;
        locations."/".proxyPass = "http://127.0.0.1:9877";
      };
    };
  };

  alcachofa.remoteDeploy.postSwitchHealthchecks = [ "nginx.service" ];

  alcachofa.holdingPage = {
    enable = true;
    domains = [ hostDomain ];
    useACMEHost = certHost;
    image = ./bird.jpg;
    plate = "Magpie, Pica caudata";
    alt = "A magpie on open ground before a tuft of dry grass, black and white with a long iridescent tail.";
    credit = "Magpie, <i>Pica caudata</i>. Archibald Thorburn, from Lilford's <i>Coloured Figures of the Birds of the British Islands</i> (1885-97). Public domain, via Wikimedia Commons.";
  };
}
