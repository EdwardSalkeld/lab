{ ... }:

let
  lokiDomain = "loki.alcachofa.faith";
  lokiPort = 3100;
in
{
  fileSystems."/var/lib/loki" = {
    device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi5";
    fsType = "ext4";
  };

  alcachofa.partridge.reverseProxy.routes.${lokiDomain} = {
    port = lokiPort;
    formerDomains = [ "loki.int.alcachofa.faith" ];
  };
  alcachofa.remoteDeploy.postSwitchHttpChecks = [ "http://127.0.0.1:${toString lokiPort}/ready" ];

  services.loki = {
    enable = true;
    dataDir = "/var/lib/loki";

    configuration = {
      auth_enabled = false;

      server = {
        http_listen_address = "127.0.0.1";
        http_listen_port = lokiPort;
        grpc_listen_port = 9096;
      };

      common = {
        instance_addr = "127.0.0.1";
        path_prefix = "/var/lib/loki";
        replication_factor = 1;

        ring.kvstore.store = "inmemory";

        storage.filesystem = {
          chunks_directory = "/var/lib/loki/chunks";
          rules_directory = "/var/lib/loki/rules";
        };
      };

      schema_config.configs = [
        {
          from = "2024-01-01";
          store = "tsdb";
          object_store = "filesystem";
          schema = "v13";
          index = {
            prefix = "index_";
            period = "24h";
          };
        }
      ];

      query_range.results_cache.cache.embedded_cache = {
        enabled = true;
        max_size_mb = 100;
      };

      compactor = {
        working_directory = "/var/lib/loki/compactor";
        retention_enabled = true;
        delete_request_store = "filesystem";
      };

      limits_config.retention_period = "30d";
      analytics.reporting_enabled = false;
    };
  };

  systemd.services.alloy = {
    after = [ "loki.service" ];
    wants = [ "loki.service" ];
  };
}
