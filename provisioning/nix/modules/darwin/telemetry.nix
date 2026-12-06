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

  # Gateway events -> Prometheus metrics (signal_to_metrics connector): request and token counts and
  # latency histograms (p50/p95 via histogram_quantile), labelled by user, team, model, status and
  # streaming. The connector emits deltas; delta_to_cumulative turns them into running totals.
  isRequest = ''log.attributes["event.name"] == "platform.inference_request"'';
  has = attr: ''${isRequest} and log.attributes["${attr}"] != nil'';
  eventLabels = map (key: { inherit key; default_value = "none"; }) [
    "platform.user" "platform.team" "platform.model_alias" "platform.status"
  ] ++ [ { key = "platform.stream"; default_value = false; } ];
  eventMetric = name: description: conditions: kind: {
    inherit name description conditions;
    attributes = eventLabels;
  } // kind;
  sumOf = attr: { sum.value = ''log.attributes["${attr}"]''; };
  histogramOf = attr: buckets: { unit = "ms"; histogram = { value = ''log.attributes["${attr}"]''; inherit buckets; }; };
  eventMetrics = [
    (eventMetric "platform.requests" "Gateway requests" [ isRequest ] { sum.value = "1"; })
    (eventMetric "platform.tokens.input" "Input tokens" [ (has "gen_ai.usage.input_tokens") ] (sumOf "gen_ai.usage.input_tokens"))
    (eventMetric "platform.tokens.output" "Output tokens" [ (has "gen_ai.usage.output_tokens") ] (sumOf "gen_ai.usage.output_tokens"))
    (eventMetric "platform.request.duration" "Request duration" [ (has "platform.duration_ms") ]
      (histogramOf "platform.duration_ms" [ 250 500 1000 2500 5000 10000 30000 60000 120000 300000 ]))
    (eventMetric "platform.ttft" "Time to first token (streamed requests)" [ (has "platform.ttft_ms") ]
      (histogramOf "platform.ttft_ms" [ 100 250 500 1000 2000 5000 10000 30000 ]))
  ];

  otelConfig = pkgs.writeText "otelcol.yaml" (builtins.toJSON {
    receivers.otlp.protocols.http.endpoint = "127.0.0.1:${toString otelPort}";
    connectors.signal_to_metrics.logs = eventMetrics;
    processors = { batch = { }; delta_to_cumulative = { }; };
    exporters = {
      file = {
        path = "${state}/events/events.jsonl";
        format = "json";
        rotation = { max_megabytes = 100; max_backups = 100; };
      };
      prometheus.endpoint = "127.0.0.1:8889";
    };
    service.pipelines = {
      logs = { receivers = [ "otlp" ]; processors = [ "batch" ]; exporters = [ "file" "signal_to_metrics" ]; };
      metrics = {
        receivers = [ "otlp" "signal_to_metrics" ];
        processors = [ "delta_to_cumulative" "batch" ];
        exporters = [ "prometheus" ];
      };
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

  # Plugins come from Nix, never downloaded at runtime. Grafana 13 no longer bundles the Prometheus
  # data source and otherwise tries to install it from grafana.com into its (read-only) store path.
  grafanaPlugins = pkgs.linkFarm "grafana-plugins" (map (p: { name = p.pname; path = p; }) [
    pkgs.grafanaPlugins.prometheus
  ]);

  dashboardsDir = pkgs.runCommand "grafana-dashboards" { } ''
    mkdir -p $out
    cp ${pkgs.writeText "ai-node.json" (builtins.toJSON (import ./dashboards/ai-node.nix))} $out/ai-node.json
  '';

  grafanaProvisioning = pkgs.runCommand "grafana-provisioning" { } ''
    mkdir -p $out/datasources $out/dashboards $out/plugins $out/alerting
    cp ${pkgs.writeText "prometheus.yaml" (builtins.toJSON {
      apiVersion = 1;
      # Delete and recreate at every start: Grafana cannot change the uid of an existing data
      # source (an earlier config left one with a generated uid, and startup failed with "data
      # source not found"). It is provisioned and read-only, so nothing is lost.
      deleteDatasources = [ { name = "Prometheus"; orgId = 1; } ];
      datasources = [ {
        name = "Prometheus"; uid = "prometheus"; type = "prometheus";
        url = "http://127.0.0.1:9090"; isDefault = true; editable = false;
      } ];
    })} $out/datasources/prometheus.yaml
    cp ${pkgs.writeText "platform.yaml" (builtins.toJSON {
      apiVersion = 1;
      providers = [ {
        name = "platform"; type = "file"; disableDeletion = true; allowUiUpdates = false;
        options.path = "${dashboardsDir}";
      } ];
    })} $out/dashboards/platform.yaml
  '';

  grafanaIni = pkgs.writeText "grafana.ini" ''
    [server]
    http_addr = 127.0.0.1
    http_port = ${toString grafanaPort}
    [paths]
    data = ${state}/grafana
    logs = ${logs}
    provisioning = ${grafanaProvisioning}
    plugins = ${grafanaPlugins}
    [plugins]
    preinstall_disabled = true
    [log]
    # Console only: launchd writes stdout to <logDir>/grafana.log and log-rotate rotates it. The
    # default "console file" made Grafana write every line twice into that file and rotate it too.
    mode = console
    level = warn
    # Empty search index (no user dashboards) -> a warning every ~45 s.
    filters = search-manifest-watcher:error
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
