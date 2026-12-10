{ config, lib, ... }:

let
  cfg = config.alcachofa.partridge.reverseProxy;
  routes = lib.attrValues cfg.routes;
  domains = lib.attrNames cfg.routes ++ lib.concatMap (route: route.formerDomains) routes;
in
{
  options.alcachofa.partridge.reverseProxy = {
    acmeHost = lib.mkOption {
      type = lib.types.str;
      default = "partridge.int.alcachofa.faith";
      description = "Shared ACME certificate host used by Partridge proxied services.";
    };

    routes = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            host = lib.mkOption {
              type = lib.types.str;
              default = "127.0.0.1";
              description = "Upstream host to proxy to.";
            };

            port = lib.mkOption {
              type = lib.types.port;
              description = "Upstream port to proxy to.";
            };

            allowedCIDRs = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Client CIDRs allowed to use this route; an empty list allows all clients.";
            };

            formerDomains = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Earlier names for this route, still served and kept on the certificate while callers move to the new one.";
            };
          };
        }
      );
      default = { };
      description = "HTTPS reverse proxy routes served with the shared Partridge ACME certificate.";
    };
  };

  config = lib.mkIf (cfg.routes != { }) {
    security.acme.certs.${cfg.acmeHost}.extraDomainNames = domains;

    services.nginx.virtualHosts = lib.mapAttrs (_domain: route: {
      serverAliases = route.formerDomains;
      forceSSL = true;
      useACMEHost = cfg.acmeHost;
      locations."/" = {
        proxyPass = "http://${route.host}:${toString route.port}";
        extraConfig = lib.optionalString (route.allowedCIDRs != [ ]) (
          (lib.concatMapStringsSep "\n" (cidr: "allow ${cidr};") route.allowedCIDRs) + "\ndeny all;"
        );
      };
    }) cfg.routes;
  };
}
