# The Cloudflare DNS API token, as the environment file that ACME certificates
# using dnsProvider = "cloudflare" point environmentFile at. Fourth pushes it
# from the secrets store (docs/lab-secrets.md).
{ config, lib, ... }:

let
  cfg = config.alcachofa.webTls;
in
{
  options.alcachofa.webTls = {
    cloudflareTokenStoreKey = lib.mkOption {
      type = lib.types.str;
      description = "Name of this host's Cloudflare token in the secrets store, which fourth pushes.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = config.alcachofa.labSecrets.files."acme-cloudflare.env".path;
      description = "The file holding CF_DNS_API_TOKEN, for security.acme.certs.<name>.environmentFile.";
    };
  };

  # lego reads the token afresh on each run, so a new one needs no restart.
  config.alcachofa.labSecrets.files."acme-cloudflare.env".env.CF_DNS_API_TOKEN =
    cfg.cloudflareTokenStoreKey;
}
