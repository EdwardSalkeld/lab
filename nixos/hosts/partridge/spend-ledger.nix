{
  config,
  pkgs,
  spendLedgerPackages,
  ...
}:

let
  user = "spend_ledger";
  domain = "spend-ledger.alcachofa.faith";
  port = 8082;
  credentials = "/var/lib/spend-ledger-secrets/credentials.env";
  withAgentToken = import ../../modules/ledger-agent-token.nix { inherit pkgs; };
in
{
  # Magpie's chatting handler holds the same token, in the secrets store's
  # magpie_chatting_handler_env.
  alcachofa.labSecrets.files."spend-ledger-ingest.env" = {
    env.LEDGER_INGEST_TOKEN = "partridge_ledger_ingest_token";
    restartUnits = [ "spend-ledger.service" ];
  };
  users.groups.${user} = { };
  users.users.${user} = {
    isSystemUser = true;
    group = user;
  };

  services.postgresql.ensureDatabases = [ user ];
  services.postgresql.ensureUsers = [
    {
      name = user;
      ensureDBOwnership = true;
    }
  ];

  alcachofa.partridge.reverseProxy.routes.${domain} = {
    inherit port;
    allowedCIDRs = [
      "10.4.0.0/23"
      "100.64.0.0/10"
      "fd7a:115c:a1e0::/48"
    ];
  };

  # Generate browser credentials on the host. The shared ingestion token from
  # the secrets store overrides the fallback token in this file.
  systemd.services.spend-ledger-secrets = {
    description = "Create spend ledger credentials on first start";
    before = [ "spend-ledger.service" ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "spend-ledger-secrets";
      StateDirectoryMode = "0700";
      UMask = "0077";
      RemainAfterExit = true;
    };
    script = ''
      set -o pipefail
      if [ ! -s ${credentials} ]; then
        {
          printf 'LEDGER_UI_USER=edward\nLEDGER_UI_PASSWORD='
          ${pkgs.openssl}/bin/openssl rand -hex 32 | tr -d '\n'
          printf '\nLEDGER_INGEST_TOKEN='
          ${pkgs.openssl}/bin/openssl rand -hex 32 | tr -d '\n'
          printf '\n'
        } > ${credentials}.tmp
        mv ${credentials}.tmp ${credentials}
      fi
    '';
  };

  systemd.services.spend-ledger = {
    description = "Spend ledger web and API service";
    wantedBy = [ "multi-user.target" ];
    after = [
      "postgresql.service"
      "postgresql-setup.service"
      "spend-ledger-secrets.service"
    ];
    requires = [
      "postgresql.service"
      "postgresql-setup.service"
      "spend-ledger-secrets.service"
    ];
    environment = {
      LEDGER_DATABASE_URL = "postgresql+psycopg:///spend_ledger?host=/run/postgresql";
      LEDGER_HOST = "127.0.0.1";
      LEDGER_PORT = toString port;
    };
    serviceConfig = {
      User = user;
      Group = user;
      EnvironmentFile = [
        credentials
        config.alcachofa.labSecrets.files."spend-ledger-ingest.env".path
      ];
      ExecStartPre = "${spendLedgerPackages.migrate}/bin/spend-ledger-migrate upgrade head";
      ExecStart = "${withAgentToken}/bin/with-ledger-agent-token LEDGER_INGEST_TOKEN LEDGER_AGENT_TOKEN ${spendLedgerPackages.api}/bin/spend-ledger";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}
