# LLM gateway: LiteLLM proxy (SPEC.md §5.4). Local models only: the model list is generated from
# active registry entries on this node and points at the local engine. No premium providers, ever.
{ config, lib, pkgs, sources, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  cfg = config.platform.gateway;
  engine = config.platform.engine;

  # One entry per alias of every served model, pointing at that model's own engine endpoint.
  modelList = lib.concatLists (
    lib.mapAttrsToList (
      _: e:
      map (alias: {
        model_name = alias;
        litellm_params = {
          model = "openai/${e.id}";
          api_base = "http://${engine.bind}:${toString e.port}/v1";
          api_key = "unused";
        };
      }) e.aliases
    ) engine.endpoints
  );

  # YAML is a superset of JSON, so builtins.toJSON produces a valid LiteLLM config.
  litellmConfig = {
    model_list = modelList;
    litellm_settings = {
      callbacks = "platform_hooks.proxy_handler_instance";
      turn_off_message_logging = true; # never pass prompt/completion content to callbacks
      drop_params = true;
    };
    # Model API by Tailscale identity, every other route by master key (platform_auth.py).
    general_settings = {
      master_key = "os.environ/LITELLM_MASTER_KEY";
      custom_auth = "platform_auth.user_api_key_auth";
    };
  };

  adapterDir = sources.gatewayAdapter;
  workdir = pkgs.runCommand "litellm-workdir" { } ''
    mkdir -p $out
    cp ${pkgs.writeText "config.yaml" (builtins.toJSON litellmConfig)} $out/config.yaml
    cp ${adapterDir}/platform_auth.py ${adapterDir}/platform_hooks.py ${adapterDir}/platform_events.py $out/
  '';

  # The master key never enters the Nix store (world-readable): it is generated on the node, once,
  # into a file only the service account can read, and handed to LiteLLM through the environment
  # (launchd cannot read env files, hence the wrapper).
  secretsDir = "${config.platform.stateDir}/secrets";
  masterKeyFile = "${secretsDir}/litellm-master-key";
  start = pkgs.writeShellScript "gateway-start" ''
    set -eu
    LITELLM_MASTER_KEY="$(cat ${masterKeyFile})"
    export LITELLM_MASTER_KEY
    exec ${cfg.python}/bin/python3 -m litellm.proxy.proxy_cli "$@"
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

  # After the service account exists, before launchd starts the gateway. Kept across deploys;
  # to rotate: delete the file and redeploy.
  config.system.activationScripts.users.text = lib.mkAfter ''
    mkdir -p ${secretsDir}
    chown ${config.platform.serviceUser}:${config.platform.serviceUser} ${secretsDir}
    chmod 0700 ${secretsDir}
    if [ ! -s ${masterKeyFile} ]; then
      echo "generating the gateway master key..." >&2
      (umask 077; printf 'sk-%s\n' "$(${pkgs.openssl}/bin/openssl rand -hex 32)" > ${masterKeyFile})
    fi
    chown ${config.platform.serviceUser}:${config.platform.serviceUser} ${masterKeyFile}
    chmod 0400 ${masterKeyFile}
  '';

  config.launchd.daemons.gateway.serviceConfig = {
    ProgramArguments = launchdLib.waitForNix { cwd = "${workdir}"; } [
      "${start}"
      "--config" "${workdir}/config.yaml"
      "--host" "127.0.0.1"
      "--port" (toString cfg.port)
    ];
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
