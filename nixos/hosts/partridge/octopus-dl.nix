{
  config,
  pkgs,
  octopusDlPackage,
  ...
}:

let
  user = "octopusdl";
  group = "octopusdl";
  dbName = "scheduler";
  triggerDomain = "octopus-dl.int.alcachofa.faith";
  triggerPort = 8790;
  psql = "${config.services.postgresql.package}/bin/psql";
  meterSecret = key: {
    sopsFile = ./secrets/octopus-dl-meters.yaml;
    inherit key;
    owner = "postgres";
    group = "postgres";
  };
in
{
  # The endpoint is deliberately restricted at nginx to the Magpie worker's
  # tailnet and LAN addresses. The worker and Partridge share the 10.4.1.0/24
  # LAN, and its route to Partridge uses that address rather than Tailscale.
  # The downloader itself remains bound to loopback, so no Octopus credentials
  # or trigger API are reachable directly from the network.
  alcachofa.partridge.reverseProxy.routes.${triggerDomain} = {
    port = triggerPort;
    allowedCIDRs = [
      "100.74.103.13/32"
      "10.4.1.1/24"
    ];
  };

  sops.secrets."octopus-dl/octopus_api_key" = {
    sopsFile = ./secrets/octopus-dl.yaml;
    key = "octopus_api_key";
    owner = user;
    inherit group;
  };

  sops.templates."octopus-dl.env" = {
    owner = user;
    inherit group;
    mode = "0400";
    content = ''
      OCTOPUS_API_KEY=${config.sops.placeholder."octopus-dl/octopus_api_key"}
    '';
  };

  # The meter identifiers live in the octopus_meters table rather than in the
  # octopus-dl source. They are kept in sops only so they stay out of this
  # public repository; db-setup writes them to the table on every start.
  sops.secrets."octopus-dl/electricity_mpan" = meterSecret "electricity_mpan";
  sops.secrets."octopus-dl/electricity_serial" = meterSecret "electricity_serial";
  sops.secrets."octopus-dl/gas_mprn" = meterSecret "gas_mprn";
  sops.secrets."octopus-dl/gas_serial" = meterSecret "gas_serial";

  sops.templates."octopus-dl-meters.sql" = {
    owner = "postgres";
    group = "postgres";
    mode = "0400";
    restartUnits = [ "octopus-dl-db-setup.service" ];
    content = ''
      INSERT INTO octopus_meters (usage_type, meter_point, serial_number) VALUES
        ('electricity', '${config.sops.placeholder."octopus-dl/electricity_mpan"}', '${
          config.sops.placeholder."octopus-dl/electricity_serial"
        }'),
        ('gas', '${config.sops.placeholder."octopus-dl/gas_mprn"}', '${
          config.sops.placeholder."octopus-dl/gas_serial"
        }')
      ON CONFLICT (usage_type) DO UPDATE SET
        meter_point = EXCLUDED.meter_point,
        serial_number = EXCLUDED.serial_number;
    '';
  };

  users.groups.${group} = { };
  users.users.${user} = {
    isSystemUser = true;
    inherit group;
  };

  # octopus-dl connects to PostgreSQL over the local socket using peer
  # authentication, so the OS user name must match a PostgreSQL role.
  services.postgresql.ensureUsers = [
    { name = user; }
  ];

  systemd.services.octopus-dl-db-setup = {
    description = "Create the octopus-dl tables and grant octopus-dl access";
    after = [
      "postgresql.service"
      "postgresql-setup.service"
    ];
    requires = [
      "postgresql.service"
      "postgresql-setup.service"
    ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "postgres";
      Group = "postgres";
    };
    # Only table-level privileges are granted: CONNECT on the database and
    # USAGE on the public schema are already held by PUBLIC by default, and
    # granting them per role rewrites shared catalog rows (pg_database, the
    # public pg_namespace) that other db-setup units also touch — the source of
    # the "tuple concurrently updated" race. A per-table grant touches only this
    # table's row, so no ordering against the other units is needed.
    script = ''
            ${psql} -v ON_ERROR_STOP=1 --dbname=${dbName} <<'SQL'
            CREATE TABLE IF NOT EXISTS usages (
              consumption double precision NOT NULL,
              interval_start timestamptz NOT NULL,
              interval_end timestamptz NOT NULL,
              usage_type text NOT NULL,
              PRIMARY KEY (interval_start, usage_type)
            );
            CREATE TABLE IF NOT EXISTS octopus_api_responses (
              id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
              requested_at timestamptz NOT NULL,
              usage_type text NOT NULL,
              request_url text NOT NULL,
              status_code integer NOT NULL,
              body text NOT NULL,
              body_sha256 text NOT NULL,
              transport_error text
            );
            ALTER TABLE octopus_api_responses
              ADD COLUMN IF NOT EXISTS transport_error text;
            CREATE INDEX IF NOT EXISTS octopus_api_responses_requested_at_idx
              ON octopus_api_responses (requested_at DESC);
            CREATE TABLE IF NOT EXISTS octopus_meters (
              usage_type text PRIMARY KEY,
              meter_point text NOT NULL,
              serial_number text NOT NULL
            );
            GRANT SELECT, INSERT, UPDATE ON TABLE usages TO ${user};
            GRANT SELECT ON TABLE octopus_meters TO ${user};
            GRANT SELECT, INSERT ON TABLE octopus_api_responses TO ${user};
            GRANT USAGE ON SEQUENCE octopus_api_responses_id_seq TO ${user};
      SQL
            ${psql} -v ON_ERROR_STOP=1 --dbname=${dbName} \
              --file=${config.sops.templates."octopus-dl-meters.sql".path}
    '';
  };

  systemd.services.octopus-dl = {
    description = "Download Octopus Energy consumption data";
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "postgresql.service"
      "octopus-dl-db-setup.service"
    ];
    requires = [ "octopus-dl-db-setup.service" ];
    environment = {
      DB_HOST = "/run/postgresql";
      DB_PORT = "5432";
      DB_USER = user;
      DB_NAME = dbName;
      DB_SSLMODE = "disable";
    };
    serviceConfig = {
      Type = "oneshot";
      User = user;
      Group = group;
      EnvironmentFile = config.sops.templates."octopus-dl.env".path;
      ExecStart = "${octopusDlPackage}/bin/octopus-dl";
      NoNewPrivileges = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
    };
  };

  systemd.services.octopus-dl-trigger = {
    description = "Serve the manual Octopus Energy download trigger";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "postgresql.service"
      "octopus-dl-db-setup.service"
    ];
    requires = [ "octopus-dl-db-setup.service" ];
    environment = {
      DB_HOST = "/run/postgresql";
      DB_PORT = "5432";
      DB_USER = user;
      DB_NAME = dbName;
      DB_SSLMODE = "disable";
    };
    serviceConfig = {
      User = user;
      Group = group;
      EnvironmentFile = config.sops.templates."octopus-dl.env".path;
      ExecStart = "${octopusDlPackage}/bin/octopus-dl -listen-addr 127.0.0.1:${toString triggerPort}";
      Restart = "on-failure";
      NoNewPrivileges = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
    };
  };

  systemd.timers.octopus-dl = {
    description = "Daily Octopus Energy consumption download";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:00:00";
      Persistent = true;
      RandomizedDelaySec = "20m";
      Unit = "octopus-dl.service";
    };
  };
}
