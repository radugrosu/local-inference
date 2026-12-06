# Inference engine: llama-server (llama.cpp, Metal), one process per active model (SPEC.md §5.2).
# Everything is a command-line flag, declared here; nothing is configured at runtime. Each server
# waits until model-fetch has verified its files, binds to 127.0.0.1 only and runs as the platform
# service account. The gateway reaches models through `platform.engine.endpoints`.
{ config, lib, pkgs, inventory, nodeName, ... }:
let
  cfg = config.platform.engine;
  llama = pkgs.callPackage ../../pkgs/llama-cpp.nix { };

  active = lib.filterAttrs
    (_: m: m.status == "active" && m.node == nodeName && m.engine == "llama-server")
    inventory.models;
  names = lib.sort (a: b: a < b) (lib.attrNames active);

  endpoints = lib.listToAttrs (lib.imap0 (i: name: lib.nameValuePair name {
    port = cfg.basePort + i;
    id = active.${name}.engine_model_id;
    aliases = active.${name}.aliases;
  }) names);

  serverArgs = name: m:
    let
      dir = "${config.platform.models.dir}/${name}";
      load = m.load or { };
      parallel = load.parallel or 1;
    in
    [
      "${llama}/bin/llama-server"
      "--model" "${dir}/${m.model_file}"
      "--alias" m.engine_model_id
      "--host" cfg.bind
      "--port" (toString endpoints.${name}.port)
      "--parallel" (toString parallel)
      "--metrics"     # Prometheus endpoint, scraped by telemetry.nix
      "--no-webui"
    ]
    # Per-request context limit from a shared KV pool of parallel × context_length.
    ++ lib.optionals (load ? context_length) [
      "--kv-unified" "--kv-unified-per-slot" (toString load.context_length)
    ]
    ++ lib.optionals (m ? draft_file) [
      "--model-draft" "${dir}/${m.draft_file}" "--spec-type" "draft-mtp"
    ];

  serverJob = name: m:
    let stamp = "${config.platform.models.dir}/${name}/.verified-${m.revision}"; in
    lib.nameValuePair "engine-${name}" {
      serviceConfig = {
        # Wait for the verified download, then become llama-server ($0 = name, $@ = args).
        ProgramArguments = [
          "/bin/sh" "-c" ''/bin/wait4path /nix/store && until [ -f ${stamp} ]; do sleep 30; done; exec "$@"'' "llama-server"
        ] ++ serverArgs name m;
        UserName = config.platform.serviceUser;
        EnvironmentVariables.HOME = config.platform.stateDir;
        RunAtLoad = true;
        KeepAlive = true;
        StandardOutPath = "${config.platform.logDir}/engine-${name}.log";
        StandardErrorPath = "${config.platform.logDir}/engine-${name}.log";
      };
    };
in
{
  options.platform.engine = {
    bind = lib.mkOption { type = lib.types.str; default = "127.0.0.1"; };
    basePort = lib.mkOption {
      type = lib.types.port;
      default = 8100;
      description = "First port; active models get basePort, basePort+1, … in name order.";
    };
    package = lib.mkOption { type = lib.types.package; default = llama; readOnly = true; };
    endpoints = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      default = endpoints;
      description = "model name -> { port, id, aliases } for every served model.";
    };
  };

  config = {
    assertions = lib.mapAttrsToList (name: m: {
      assertion = m.format == "gguf" && m ? model_file;
      message = "model ${name}: llama-server needs format = \"gguf\" and model_file";
    }) active
    # Same budget rule as tools/check_inventory.py, enforced at build time too: a deploy runs from a
    # local checkout and must not rely on CI having run.
    ++ (let
      onNode = lib.filterAttrs (_: m: m.status == "active" && m.node == nodeName) inventory.models;
      sum = f: lib.foldl' (acc: m: acc + f m) 0 (lib.attrValues onNode);
      mem = sum (m: m.memory.weights_gb + m.memory.kv_budget_gb);
      disk = sum (m: m.disk_gb);
      node = inventory.nodes.${nodeName};
    in [
      { assertion = mem <= node.memory_budget_gb.models;
        message = "active models on ${nodeName} need ${toString mem} GB memory, budget is ${toString node.memory_budget_gb.models} GB"; }
      { assertion = disk <= node.disk_budget_gb.models;
        message = "active models on ${nodeName} need ${toString disk} GB disk, budget is ${toString node.disk_budget_gb.models} GB"; }
    ]);

    launchd.daemons = lib.listToAttrs (lib.mapAttrsToList serverJob active);
  };
}
