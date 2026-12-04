# Inference engine: LM Studio headless (llmster), MLX engine (SPEC.md §5.2).
# LM Studio is not packaged in nixpkgs; it is installed with its own installer under the admin
# user, and this module only runs it. Models are managed by LM Studio (~/.lmstudio/models);
# syncing them from registry/models is a TODO (tools/sync-models).
#
# Rules: listen on 127.0.0.1 only (phase 2: the VM bridge interface), never the tailnet;
# LM Link stays disabled on this node. contracts/node verifies the API.
#
# Observed on a managed laptop, 2026-12-04 (llmster 0.1.3-1; installed, then removed):
# - Installer: `curl -fsSL https://lmstudio.ai/install.sh` → ~/.lmstudio (3.9 GB), no sudo, SHA-512
#   checked. `--no-modify-path` is NOT honoured: `llmster bootstrap` still appends a PATH block to
#   ~/.zshrc (creating it), ~/.bashrc, ~/.bash_profile, ~/.profile. Also writes ~/.lmstudio-home-pointer.
# - Start: `lms daemon up` (forks, returns), then `lms server start --port 1234 --bind 127.0.0.1`.
#   The daemon is a plain user process (~0.8 GB RSS idle), not a launchd job.
# - Runtimes are separate downloads: `lms runtime get 'mlx-llm@<version>' -y` (1.15.2 tested);
#   pin the version, settings has autoUpdateExtensionPacks = false by default.
# - `lms get <hf-url> --mlx -y` downloads via the daemon: killing the CLI does NOT cancel it,
#   only `lms daemon down` does. No revision pinning in `lms get`; verify the HF sha separately.
# - TODO(M1) check on Mac A: JIT loading is on by default (developer.jitModelTTL, unload after
#   1 h idle) → we want explicit loads; settings key developer.apiPredictionHistoryEviction
#   (30 days) suggests API request history is kept → verify what is written to disk per request
#   (no prompt content may be stored, SPEC §6).
# - No Jamf events during install, run or download.
{ config, lib, node, ... }:
let
  cfg = config.platform.engine;
in
{
  options.platform.engine = {
    bind = lib.mkOption { type = lib.types.str; default = "127.0.0.1"; };
    port = lib.mkOption { type = lib.types.port; default = 1234; };
    user = lib.mkOption {
      type = lib.types.str;
      default = node.admin_user;
      description = "Account that owns the LM Studio installation and model files.";
    };
    command = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # TODO(M1): confirm the llmster/lms invocation that starts the server headless and binds
      # to 127.0.0.1. If the command daemonizes and returns, keep KeepAlive = false.
      default = [
        "/Users/${node.admin_user}/.lmstudio/bin/lms" "server" "start" "--port" (toString cfg.port)
      ];
    };
  };

  config.launchd.daemons.engine.serviceConfig = {
    ProgramArguments = cfg.command;
    UserName = cfg.user;
    RunAtLoad = true;
    KeepAlive = false;
    StandardOutPath = "${config.platform.logDir}/engine.log";
    StandardErrorPath = "${config.platform.logDir}/engine.log";
  };
}
