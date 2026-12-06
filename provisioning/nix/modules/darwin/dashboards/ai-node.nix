# Grafana dashboard "AI node": usage, engine and host metrics from Prometheus (SPEC.md §5.11:
# gateway events via the collector, engine exporter, node exporter).
# Provisioned read-only; edit here, not in the UI.
let
  ds = { type = "prometheus"; uid = "prometheus"; };

  # A time-series panel at grid position (x, y), 12 wide x 8 high unless given.
  ts = { title, x, y, w ? 12, h ? 8, unit ? "short", description ? "", targets }: {
    type = "timeseries";
    inherit title description;
    datasource = ds;
    gridPos = { inherit x y w h; };
    fieldConfig.defaults = { inherit unit; };
    options.legend = { displayMode = "list"; placement = "bottom"; };
    targets = builtins.genList (i:
      let t = builtins.elemAt targets i; in {
        datasource = ds;
        refId = builtins.substring i 1 "ABCDEFGH";
        expr = t.expr;
        legendFormat = t.legend or "";
      }) (builtins.length targets);
  };

  stat = { title, x, y, w ? 6, h ? 4, unit ? "short", expr, legend ? "", mappings ? [ ] }: {
    type = "stat";
    inherit title;
    datasource = ds;
    gridPos = { inherit x y w h; };
    fieldConfig.defaults = { inherit unit mappings; };
    options = { reduceOptions = { calcs = [ "lastNotNull" ]; }; colorMode = "value"; graphMode = "none"; };
    targets = [ { datasource = ds; refId = "A"; inherit expr; legendFormat = legend; } ];
  };

  row = title: y: { type = "row"; inherit title; collapsed = false; gridPos = { x = 0; inherit y; w = 24; h = 1; }; panels = [ ]; };

  upMapping = [ {
    type = "value";
    options = { "0" = { text = "DOWN"; color = "red"; }; "1" = { text = "UP"; color = "green"; }; };
  } ];
in
{
  uid = "ai-node";
  title = "AI node";
  tags = [ "platform" ];
  editable = false;
  schemaVersion = 39;
  refresh = "30s";
  time = { from = "now-6h"; to = "now"; };
  panels = [
    (row "Usage (gateway requests)" 0)
    (stat { title = "Requests (24 h)"; x = 0; y = 1; expr = "sum(increase(platform_requests[24h]))"; })
    (stat { title = "Active users (24 h)"; x = 6; y = 1; expr = "count(sum by (platform_user) (increase(platform_requests[24h])) > 0)"; })
    (stat { title = "Output tokens (24 h)"; x = 12; y = 1; expr = "sum(increase(platform_tokens_output[24h]))"; })
    (stat {
      title = "Errors (24 h)"; x = 18; y = 1; unit = "percentunit";
      expr = ''sum(increase(platform_requests{platform_status="error"}[24h])) / sum(increase(platform_requests[24h]))'';
    })
    (ts {
      title = "Requests per user"; x = 0; y = 5;
      description = "Requests per 5 min, by user (team and model in the labels).";
      targets = [ { expr = "sum by (platform_user) (increase(platform_requests[5m]))"; legend = "{{platform_user}}"; } ];
    })
    (ts {
      title = "Tokens per user"; x = 12; y = 5;
      description = "Input and output tokens per 5 min, by user.";
      targets = [
        { expr = "sum by (platform_user) (increase(platform_tokens_input[5m]))"; legend = "in {{platform_user}}"; }
        { expr = "sum by (platform_user) (increase(platform_tokens_output[5m]))"; legend = "out {{platform_user}}"; }
      ];
    })
    (ts {
      title = "Time to first token (streamed)"; x = 0; y = 13; unit = "ms";
      description = "p50 and p95 over 5 min, from the gateway's events (streamed requests only).";
      targets = [
        { expr = "histogram_quantile(0.5, sum by (le) (rate(platform_ttft_milliseconds_bucket[5m])))"; legend = "p50"; }
        { expr = "histogram_quantile(0.95, sum by (le) (rate(platform_ttft_milliseconds_bucket[5m])))"; legend = "p95"; }
      ];
    })
    (ts {
      title = "Request duration"; x = 12; y = 13; unit = "ms";
      description = "p50 and p95 over 5 min, streamed and non-streamed separately.";
      targets = [
        { expr = "histogram_quantile(0.5, sum by (le, platform_stream) (rate(platform_request_duration_milliseconds_bucket[5m])))"; legend = "p50 stream={{platform_stream}}"; }
        { expr = "histogram_quantile(0.95, sum by (le, platform_stream) (rate(platform_request_duration_milliseconds_bucket[5m])))"; legend = "p95 stream={{platform_stream}}"; }
      ];
    })

    (row "Engine (llama-server, per model)" 22)
    (stat { title = "Engine"; x = 0; y = 23; expr = ''up{job="llama-server"}''; legend = "{{model}}"; mappings = upMapping; })
    (stat { title = "Requests in progress"; x = 6; y = 23; expr = "sum(llamacpp:requests_processing)"; })
    (stat { title = "Requests waiting"; x = 12; y = 23; expr = "sum(llamacpp:requests_deferred)"; })
    (stat { title = "Generated tokens (24 h)"; x = 18; y = 23; expr = "sum(increase(llamacpp:tokens_predicted_total[24h]))"; })
    (ts {
      title = "Generation throughput"; x = 0; y = 27; unit = "tokens/s";
      description = "Tokens generated per second, averaged over 5 min (all requests together).";
      targets = [ { expr = "rate(llamacpp:tokens_predicted_total[5m])"; legend = "{{model}}"; } ];
    })
    (ts {
      title = "Prompt processing throughput"; x = 12; y = 27; unit = "tokens/s";
      description = "Prompt tokens processed per second (excluding tokens reused from the cache).";
      targets = [ { expr = "rate(llamacpp:prompt_tokens_total[5m])"; legend = "{{model}}"; } ];
    })
    (ts {
      title = "Queue"; x = 0; y = 35;
      description = "Requests being processed and requests waiting for a free slot.";
      targets = [
        { expr = "llamacpp:requests_processing"; legend = "processing {{model}}"; }
        { expr = "llamacpp:requests_deferred"; legend = "waiting {{model}}"; }
      ];
    })
    (ts {
      title = "Prompt cache hit ratio"; x = 12; y = 35; unit = "percentunit";
      description = "Share of prompt tokens reused from the KV cache (5 min).";
      targets = [ {
        expr = "rate(llamacpp:prompt_tokens_cached_total[5m]) / (rate(llamacpp:prompt_tokens_cached_total[5m]) + rate(llamacpp:prompt_tokens_total[5m]))";
        legend = "{{model}}";
      } ];
    })

    (row "Host" 43)
    (stat { title = "CPU busy"; x = 0; y = 44; unit = "percentunit"; expr = ''1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m]))''; })
    (stat { title = "Wired memory"; x = 6; y = 44; unit = "bytes"; expr = "node_memory_wired_bytes"; })
    (stat { title = "Free disk (Data)"; x = 12; y = 44; unit = "bytes"; expr = ''node_filesystem_avail_bytes{mountpoint="/System/Volumes/Data"}''; })
    (stat { title = "Swap used"; x = 18; y = 44; unit = "bytes"; expr = "node_memory_swap_used_bytes"; })
    (ts {
      title = "Memory"; x = 0; y = 48; unit = "bytes";
      description = "Model weights are memory-mapped from disk and show as active/inactive; wired is memory pinned for the GPU and kernel (e.g. KV cache, compute buffers).";
      targets = [
        { expr = "node_memory_total_bytes"; legend = "total"; }
        { expr = "node_memory_wired_bytes"; legend = "wired"; }
        { expr = "node_memory_active_bytes"; legend = "active"; }
        { expr = "node_memory_compressed_bytes"; legend = "compressed"; }
        { expr = "node_memory_free_bytes"; legend = "free"; }
      ];
    })
    (ts {
      title = "CPU and load"; x = 12; y = 48;
      targets = [
        { expr = "node_load1"; legend = "load 1m"; }
        { expr = "node_load5"; legend = "load 5m"; }
        { expr = ''count(node_cpu_seconds_total{mode="idle"})''; legend = "cores"; }
      ];
    })
    (ts {
      title = "Disk free"; x = 0; y = 56; unit = "bytes";
      targets = [ { expr = ''node_filesystem_avail_bytes{mountpoint=~"/System/Volumes/Data|/nix"}''; legend = "{{mountpoint}}"; } ];
    })
    (ts {
      title = "Network"; x = 12; y = 56; unit = "Bps";
      targets = [
        { expr = ''sum(rate(node_network_receive_bytes_total{device!~"lo.*"}[5m]))''; legend = "in"; }
        { expr = ''sum(rate(node_network_transmit_bytes_total{device!~"lo.*"}[5m]))''; legend = "out"; }
      ];
    })
  ];
}
