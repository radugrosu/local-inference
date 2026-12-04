# LLM gateway: LiteLLM proxy (SPEC.md §5.4). Local models only: the model list is generated from
# active registry entries on this node and points at the local engine. No premium providers, ever.
{ config, lib, pkgs, inventory, sources, nodeName, ... }:
let
  cfg = config.platform.gateway;
  engine = config.platform.engine;

  activeModels = lib.filterAttrs (_: m: m.status == "active" && m.node == nodeName) inventory.models;

  modelList = lib.concatLists (
    lib.mapAttrsToList (
      _: m:
      map (alias: {
        model_name = alias;
        litellm_params = {
          model = "openai/${m.engine_model_id}";
          api_base = "http://${engine.bind}:${toString engine.port}/v1";
          api_key = "unused";
        };
      }) m.aliases
    ) activeModels
  );

  # YAML is a superset of JSON, so builtins.toJSON produces a valid LiteLLM config.
  litellmConfig = {
    model_list = modelList;
    litellm_settings = {
      callbacks = "platform_hooks.proxy_handler_instance";
      turn_off_message_logging = true; # never pass prompt/completion content to callbacks
      drop_params = true;
    };
  };

  adapterDir = sources.gatewayAdapter;
  workdir = pkgs.runCommand "litellm-workdir" { } ''
    mkdir -p $out
    cp ${pkgs.writeText "config.yaml" (builtins.toJSON litellmConfig)} $out/config.yaml
    cp ${adapterDir}/platform_hooks.py ${adapterDir}/platform_events.py $out/
  '';
in
{
  options.platform.gateway = {
    port = lib.mkOption { type = lib.types.port; default = 4000; };
    python = lib.mkOption {
      type = lib.types.package;
      # TODO(M2): pin the LiteLLM version; check that nixpkgs exposes the proxy extras, otherwise
      # package litellm ourselves.
      default = pkgs.python3.withPackages (
        ps: [ ps.litellm ] ++ (ps.litellm.optional-dependencies.proxy or [ ])
      );
      description = "Python environment containing LiteLLM with its proxy dependencies.";
    };
  };

  config.launchd.daemons.gateway.serviceConfig = {
    ProgramArguments = [
      "${cfg.python}/bin/python3" "-m" "litellm.proxy.proxy_cli"
      "--config" "${workdir}/config.yaml"
      "--host" "127.0.0.1"
      "--port" (toString cfg.port)
    ];
    WorkingDirectory = "${workdir}";
    EnvironmentVariables = {
      PYTHONPATH = "${workdir}";
      HOME = config.platform.stateDir;
      POLICY_URL = "http://127.0.0.1:${toString config.platform.policy.port}/v1/decide";
      OTLP_LOGS_URL = "http://127.0.0.1:${toString config.platform.otel.httpPort}/v1/logs";
    };
    UserName = config.platform.serviceUser;
    RunAtLoad = true;
    KeepAlive = true;
    StandardOutPath = "${config.platform.logDir}/gateway.log";
    StandardErrorPath = "${config.platform.logDir}/gateway.log";
  };
}
