# Telemetry (SPEC.md §5.11): OTel Collector as the single intake, raw events as rotated JSONL
# (source of truth), Prometheus for metrics, Grafana behind `tailscale serve` with Tailscale identity.
# TODO(M2): event -> metric aggregation for dashboards (engine metrics: llama-server --metrics, scraped below)
# (OTel count/sum connectors or a small aggregator).
{ config, lib, pkgs, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  state = config.platform.stateDir;
  logs = config.platform.logDir;
  otelPort = config.platform.otel.httpPort;
  grafanaPort = config.platform.grafana.port;

  otelConfig = pkgs.writeText "otelcol.yaml" (builtins.toJSON {
    receivers.otlp.protocols.http.endpoint = "127.0.0.1:${toString otelPort}";
    processors.batch = { };
    exporters = {
      file = {
        path = "${state}/events/events.jsonl";
        format = "json";
        rotation = { max_megabytes = 100; max_backups = 100; };
      };
      prometheus.endpoint = "127.0.0.1:8889";
    };
    service.pipelines = {
      logs = { receivers = [ "otlp" ]; processors = [ "batch" ]; exporters = [ "file" ]; };
      metrics = { receivers = [ "otlp" ]; processors = [ "batch" ]; exporters = [ "prometheus" ]; };
    };
  });

  prometheusConfig = pkgs.writeText "prometheus.yml" (builtins.toJSON {
    global.scrape_interval = "15s";
    scrape_configs = [
      { job_name = "otelcol"; static_configs = [ { targets = [ "127.0.0.1:8889" ]; } ]; }
      { job_name = "node"; static_configs = [ { targets = [ "127.0.0.1:9100" ]; } ]; }
      { job_name = "prometheus"; static_configs = [ { targets = [ "127.0.0.1:9090" ]; } ]; }
      {
        job_name = "llama-server"; # llama-server --metrics: tokens/s, queue, KV usage per model
        static_configs = lib.mapAttrsToList (name: e: {
          targets = [ "${config.platform.engine.bind}:${toString e.port}" ];
          labels = { model = name; model_id = e.id; };
        }) config.platform.engine.endpoints;
      }
    ];
  });

  grafanaProvisioning = pkgs.runCommand "grafana-provisioning" { } ''
    mkdir -p $out/datasources $out/dashboards $out/plugins $out/alerting
    cp ${pkgs.writeText "prometheus.yaml" (builtins.toJSON {
      apiVersion = 1;
      datasources = [ { name = "Prometheus"; type = "prometheus"; url = "http://127.0.0.1:9090"; isDefault = true; } ];
    })} $out/datasources/prometheus.yaml
  '';

  grafanaIni = pkgs.writeText "grafana.ini" ''
    [server]
    http_addr = 127.0.0.1
    http_port = ${toString grafanaPort}
    [paths]
    data = ${state}/grafana
    logs = ${logs}
    provisioning = ${grafanaProvisioning}
    [auth]
    disable_login_form = true
    [auth.proxy]
    enabled = true
    header_name = Tailscale-User-Login
    header_property = username
    auto_sign_up = true
    [users]
    auto_assign_org_role = Viewer
    [analytics]
    reporting_enabled = false
    check_for_updates = false
    check_for_plugin_updates = false
  '';

  daemon = name: args: {
    serviceConfig = {
      ProgramArguments = launchdLib.waitForNix { } args;
      UserName = config.platform.serviceUser;
      RunAtLoad = true;
      KeepAlive = true;
      StandardOutPath = "${logs}/${name}.log";
      StandardErrorPath = "${logs}/${name}.log";
    };
  };
in
{
  options.platform = {
    otel.httpPort = lib.mkOption { type = lib.types.port; default = 4318; };
    grafana.port = lib.mkOption { type = lib.types.port; default = 3000; };
  };

  config.launchd.daemons = {
    otelcol = daemon "otelcol" [
      "${pkgs.opentelemetry-collector-contrib}/bin/otelcol-contrib" "--config" "${otelConfig}"
    ];
    prometheus = daemon "prometheus" [
      "${pkgs.prometheus}/bin/prometheus"
      "--config.file=${prometheusConfig}"
      "--storage.tsdb.path=${state}/prometheus"
      "--storage.tsdb.retention.size=15GB"
      "--web.listen-address=127.0.0.1:9090"
    ];
    node-exporter = daemon "node-exporter" [
      "${pkgs.prometheus-node-exporter}/bin/node_exporter" "--web.listen-address=127.0.0.1:9100"
    ];
    grafana = daemon "grafana" [
      "${pkgs.grafana}/bin/grafana" "server"
      "--homepath" "${pkgs.grafana}/share/grafana"
      "--config" "${grafanaIni}"
    ];
  };
}
