# Policy service (SPEC.md §5.5): allow/deny + attribution tags, called inline by the gateway.
{ config, lib, pkgs, inventory, sources, nodeName, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  cfg = config.platform.policy;
  src = sources.policyService;
  inventoryJson = pkgs.writeText "inventory.json" (builtins.toJSON inventory);
in
{
  options.platform.policy.port = lib.mkOption { type = lib.types.port; default = 4010; };

  config.launchd.daemons.policy-service.serviceConfig = {
    ProgramArguments = launchdLib.waitForNix { cwd = "${src}"; } [
      "${pkgs.python3}/bin/python3" "-m" "policy_service.server"
    ];
    EnvironmentVariables = {
      PYTHONPATH = "${src}";
      INVENTORY_JSON = "${inventoryJson}";
      POLICY_NODE = nodeName;
      POLICY_HOST = "127.0.0.1";
      POLICY_PORT = toString cfg.port;
    };
    UserName = config.platform.serviceUser;
    RunAtLoad = true;
    KeepAlive = true;
    StandardOutPath = "${config.platform.logDir}/policy-service.log";
    StandardErrorPath = "${config.platform.logDir}/policy-service.log";
  };
}
