{
  config,
  lib,
  ...
}:

let
  dbName = "wantlist";
  role = "wantlist";
  lanCidr = "10.4.1.0/24";
  lanInterface = "ens18";
  # Kite's tailnet address: MCM connects to postgres.alcachofa.faith, which
  # resolves to Partridge's tailnet address.
  tailnetClientCidr = "100.77.23.72/32";
  psql = "${config.services.postgresql.package}/bin/psql";
  secretPath = config.alcachofa.labSecrets.files."mcm-db-password".path;
in
{
  # Database for MCM on Kite. Its existing database and role retain their
  # historical Wantlist names to avoid a data migration. Only MCM's Postgres
  # lives on Partridge. Postgres already listens on all interfaces (see
  # scheduler-db.nix) — this adds the login role, its pg_hba rules and a password.
  # The role OWNS its database so the app can run its own Alembic migrations.
  # The password is the store's mcm_db_password, which Kite also reads
  # (kite/mcm.nix).
  alcachofa.labSecrets.files."mcm-db-password" = {
    content = "mcm_db_password";
    owner = "postgres";
    group = "postgres";
    restartUnits = [ "mcm-db-setup.service" ];
  };

  services.postgresql.ensureDatabases = [ dbName ];
  services.postgresql.ensureUsers = [
    {
      name = role;
      ensureDBOwnership = true;
    }
  ];

  # Open 5432 on the LAN interface (mirrors postgres-readonly); tailscale0 is
  # already a trusted interface. Postgres rejects any MCM connection without a
  # matching rule, so the role is restricted at the pg_hba layer to the LAN
  # subnet and Kite's tailnet address. Appended after the base rules in
  # scheduler-db.nix.
  networking.firewall.interfaces.${lanInterface}.allowedTCPPorts = [ 5432 ];
  services.postgresql.authentication = lib.mkAfter ''
    host ${dbName} ${role} ${lanCidr} scram-sha-256
    host ${dbName} ${role} ${tailnetClientCidr} scram-sha-256
  '';

  systemd.services.mcm-db-setup = {
    description = "Configure the MCM database role password";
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
      # Stays active, so a push of a new password try-restarts it and sets it.
      RemainAfterExit = true;
      User = "postgres";
      Group = "postgres";
    };
    script = ''
      db_password="$(tr -d '\n' < ${secretPath})"
      ${psql} -v ON_ERROR_STOP=1 --set=db_password="$db_password" --dbname=postgres <<'SQL'
      ALTER ROLE ${role} WITH LOGIN PASSWORD :'db_password';
      SQL
    '';
  };
}
