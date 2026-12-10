{ pkgs, ... }:

let
  prometheusDomain = "prometheus.alcachofa.faith";
  prometheusPort = 9090;
  blackboxConfig = pkgs.writeText "blackbox-exporter.yml" ''
    modules:
      http_2xx:
        prober: http
        timeout: 10s
        http:
          preferred_ip_protocol: ip4
          valid_http_versions: [ "HTTP/1.1", "HTTP/2.0" ]
          follow_redirects: true
  '';
  # A host scraped at its tailnet address. The instance label keeps the LAN
  # name these series have always carried, so dashboards, alert rules and
  # history are unaffected by which network the scrape crosses.
  tailnetTarget = host: port: {
    targets = [ "${host}.ts.alcachofa.faith:${toString port}" ];
    labels.instance = "${host}.int.alcachofa.faith:${toString port}";
  };
in
{
  fileSystems."/var/lib/prometheus" = {
    device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi4";
    fsType = "ext4";
  };

  alcachofa.partridge.reverseProxy.routes.${prometheusDomain} = {
    port = prometheusPort;
    formerDomains = [ "prometheus.int.alcachofa.faith" ];
  };
  alcachofa.remoteDeploy.postSwitchHttpChecks = [
    "http://127.0.0.1:${toString prometheusPort}/-/ready"
  ];

  services.prometheus.exporters.blackbox = {
    enable = true;
    listenAddress = "127.0.0.1";
    configFile = blackboxConfig;
  };

  services.prometheus = {
    enable = true;
    listenAddress = "127.0.0.1";
    port = prometheusPort;
    stateDir = "prometheus";

    globalConfig = {
      scrape_interval = "15s";
    };

    scrapeConfigs = [
      {
        job_name = "prometheus-self";
        static_configs = [
          { targets = [ "localhost:9090" ]; }
        ];
      }
      {
        # Scraped through Magpie's nginx so the exporters themselves need not
        # listen on the network. The instance label changes shape as a result:
        # it is now the vhost, not magpie plus an exporter port.
        job_name = "bbmb";
        scrape_interval = "5s";
        scheme = "https";
        static_configs = [
          { targets = [ "chatting-bbmb.int.alcachofa.faith" ]; }
        ];
      }
      {
        job_name = "billy";
        scrape_interval = "5s";
        scheme = "https";
        static_configs = [
          { targets = [ "chatting-handler.int.alcachofa.faith" ]; }
        ];
      }
      {
        job_name = "chatting-worker";
        scrape_interval = "5s";
        scheme = "https";
        static_configs = [
          { targets = [ "chatting-worker.int.alcachofa.faith" ]; }
        ];
      }
      {
        # Public HTTP(S) availability checks.  The target URL is retained as
        # `instance` so alerts name the affected site rather than the exporter.
        job_name = "http-probe";
        metrics_path = "/probe";
        params.module = [ "http_2xx" ];
        static_configs = [
          {
            targets = [
              "https://rumandpopcorn.com"
              "https://salkeld.net"
              "https://liff.salkeld.net"
            ];
          }
        ];
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "instance";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:9115";
          }
        ];
      }
      {
        job_name = "mcm";
        scheme = "https";
        metrics_path = "/metrics";
        static_configs = [
          { targets = [ "mcm.alcachofa.faith" ]; }
        ];
      }
      {
        job_name = "cadvisor";
        scrape_interval = "5s";
        static_configs = [ (tailnetTarget "fourth" 8080) ];
      }
      {
        job_name = "node";
        static_configs = [
          {
            # Sol and Luna are not on the tailnet, and Partridge is this host.
            targets = [
              "sol.int.alcachofa.faith:9100"
              "luna.int.alcachofa.faith:9100"
              "falcon.ts.alcachofa.faith:9100"
              "partridge.int.alcachofa.faith:9100"
            ];
          }
          (tailnetTarget "fourth" 9100)
          (tailnetTarget "magpie" 9100)
          (tailnetTarget "kite" 9100)
        ];
      }
      {
        job_name = "partridge-postgres";
        static_configs = [
          { targets = [ "partridge.int.alcachofa.faith:9187" ]; }
        ];
      }
      {
        job_name = "pve";
        metrics_path = "/pve";
        static_configs = [
          {
            targets = [
              "sol.int.alcachofa.faith:9221"
              "luna.int.alcachofa.faith:9221"
            ];
          }
        ];
      }
      {
        job_name = "opnsense";
        static_configs = [
          { targets = [ "127.0.0.1:8080" ]; }
        ];
      }
      {
        # node_exporter plugin on the OPNsense box itself. Separate label from
        # the Linux `node` job because OPNsense is FreeBSD and exposes different
        # metric names (no node_memory_MemAvailable_bytes etc.).
        job_name = "opnsense-node";
        static_configs = [
          { targets = [ "10.4.1.1:9100" ]; }
        ];
      }
    ];
  };

}
