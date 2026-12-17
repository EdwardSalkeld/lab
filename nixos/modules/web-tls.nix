# The Cloudflare DNS API token, as the environment file that ACME certificates
# using dnsProvider = "cloudflare" point environmentFile at. A host takes it
# either from its sops file or from fourth's push (docs/lab-secrets.md).
{ config, lib, ... }:

let
  cfg = config.alcachofa.webTls;
in
{
  options.alcachofa.webTls = {
    cloudflareTokenSopsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "sops file holding this host's cloudflare_dns_api_token.";
    };
    cloudflareTokenStoreKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Name of this host's Cloudflare token in the secrets store, which fourth pushes.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default =
        if cfg.cloudflareTokenStoreKey != null then
          config.alcachofa.labSecrets.files."acme-cloudflare.env".path
        else
          config.sops.templates."acme-cloudflare.env".path;
      description = "The file holding CF_DNS_API_TOKEN, for security.acme.certs.<name>.environmentFile.";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = (cfg.cloudflareTokenSopsFile == null) != (cfg.cloudflareTokenStoreKey == null);
          message = "alcachofa.webTls: set exactly one of cloudflareTokenSopsFile and cloudflareTokenStoreKey.";
        }
      ];
    }
    (lib.mkIf (cfg.cloudflareTokenSopsFile != null) {
      sops = {
        secrets."acme/cloudflare_dns_api_token" = {
          sopsFile = cfg.cloudflareTokenSopsFile;
          key = "cloudflare_dns_api_token";
        };
        templates."acme-cloudflare.env" = {
          mode = "0400";
          content = ''
            CF_DNS_API_TOKEN=${config.sops.placeholder."acme/cloudflare_dns_api_token"}
          '';
        };
      };
    })
    # lego reads the token afresh on each run, so a new one needs no restart.
    (lib.mkIf (cfg.cloudflareTokenStoreKey != null) {
      alcachofa.labSecrets.files."acme-cloudflare.env".env.CF_DNS_API_TOKEN = cfg.cloudflareTokenStoreKey;
    })
  ];
}
