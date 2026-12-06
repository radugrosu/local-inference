# Model weights (SPEC.md §5.2): downloaded at their pinned revisions and verified, outside the Nix
# store (100+ GB each). Engine-neutral: engines serve from <modelsDir>/<model>/ once the
# .verified-<revision> stamp exists. The job's arguments contain the inventory's store path, so a
# registry change changes the job, nix-darwin reloads it, and RunAtLoad fetches what is new.
{ config, lib, pkgs, inventory, sources, nodeName, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  cfg = config.platform.models;
  inventoryJson = pkgs.writeText "inventory.json" (builtins.toJSON inventory);
in
{
  options.platform.models.dir = lib.mkOption {
    type = lib.types.str;
    default = "${config.platform.stateDir}/models";
    description = "Where model weights live, one directory per registry entry.";
  };

  config.launchd.daemons.model-fetch.serviceConfig = {
    ProgramArguments = launchdLib.waitForNix { } [
      "${pkgs.python3}/bin/python3" "-m" "model_fetch.fetch"
      "--inventory" "${inventoryJson}"
      "--node" nodeName
      "--dir" cfg.dir
      "--hf" "${pkgs.python3Packages.huggingface-hub}/bin/hf"
    ];
    EnvironmentVariables = {
      PYTHONPATH = "${sources.modelFetch}";
      HOME = config.platform.stateDir;
      HF_HOME = "${config.platform.stateDir}/hf-home";
      HF_HUB_DISABLE_TELEMETRY = "1";
    };
    UserName = config.platform.serviceUser;
    RunAtLoad = true;
    KeepAlive = false; # one-shot; re-run: sudo launchctl kickstart -k system/org.nixos.model-fetch
    StandardOutPath = "${config.platform.logDir}/model-fetch.log";
    StandardErrorPath = "${config.platform.logDir}/model-fetch.log";
  };
}
