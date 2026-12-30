{ config, ... }:

let
  jellyfinDomain = "jellyfin.alcachofa.faith";
  navidromeDomain = "navidrome.alcachofa.faith";
  photoviewDomain = "photos.alcachofa.faith";
  mcmDomain = "mcm.alcachofa.faith";
  booksDomain = "books.alcachofa.faith";
  hostDomain = "kite.int.alcachofa.faith";
in
{
  imports = [ ../../modules/web-tls.nix ];

  alcachofa.webTls.cloudflareTokenStoreKey = "kite_acme_cloudflare_token";

  # Do not trust the whole Tailnet interface: both applications must be reached
  # through Nginx, whether the client is on the LAN or reaches Kite via Falcon.
  networking.firewall.interfaces = {
    ens18.allowedTCPPorts = [
      22
      80
      443
      9100
    ];
    tailscale0.allowedTCPPorts = [
      22
      443
    ];
  };

  security.acme = {
    acceptTerms = true;
    defaults.email = "edsalkeld@fastmail.com";
    certs.${jellyfinDomain} = {
      dnsProvider = "cloudflare";
      environmentFile = config.alcachofa.webTls.environmentFile;
      extraDomainNames = [
        navidromeDomain
        photoviewDomain
        mcmDomain
        booksDomain
        hostDomain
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
      ${jellyfinDomain} = {
        forceSSL = true;
        useACMEHost = jellyfinDomain;
        locations."/" = {
          proxyPass = "http://127.0.0.1:8096";
          proxyWebsockets = true;
        };
      };

      ${navidromeDomain} = {
        forceSSL = true;
        useACMEHost = jellyfinDomain;
        locations."/".proxyPass = "http://127.0.0.1:4533";
      };

      ${photoviewDomain} = {
        forceSSL = true;
        useACMEHost = jellyfinDomain;
        locations."/".proxyPass = "http://127.0.0.1:4001";
      };

      ${mcmDomain} = {
        forceSSL = true;
        useACMEHost = jellyfinDomain;
        locations."/".proxyPass = "http://127.0.0.1:8000";
      };

      ${booksDomain} = {
        forceSSL = true;
        useACMEHost = jellyfinDomain;
        # Kobo sync keeps its place in headers, both ways, that can be too big
        # for the defaults.
        extraConfig = "large_client_header_buffers 4 64k;";
        locations."/" = {
          proxyPass = "http://127.0.0.1:8083";
          extraConfig = ''
            # Without this Calibre-Web sends Kobos plain http addresses.
            proxy_set_header X-Scheme $scheme;
            proxy_buffer_size 128k;
            proxy_buffers 4 256k;
            proxy_busy_buffers_size 256k;
            client_max_body_size 200m;
          '';
        };
      };
    };
  };

  alcachofa.holdingPage = {
    enable = true;
    domains = [ hostDomain ];
    useACMEHost = jellyfinDomain;
    image = ./bird.jpg;
    plate = "Kite, Milvus regalis";
    alt = "A red kite perched on a pine branch, chestnut and grey plumage with a pale head.";
    credit = "Kite, <i>Milvus regalis</i>. Archibald Thorburn, from Lilford's <i>Coloured Figures of the Birds of the British Islands</i> (1885-97). Public domain, via Wikimedia Commons.";
  };
}
