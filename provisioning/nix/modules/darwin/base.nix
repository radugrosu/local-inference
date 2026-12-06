# Always-on inference node basics: Nix, power, GPU memory limit, service account, state dirs.
{ config, lib, node, ... }:
let
  svcUser = config.platform.serviceUser;
in
{
  options.platform = {
    serviceUser = lib.mkOption {
      type = lib.types.str;
      default = "_aiplatform";
      description = "Unprivileged account that runs the platform services (phase 1, native).";
    };
    stateDir = lib.mkOption { type = lib.types.str; default = "/var/lib/aiplatform"; };
    logDir = lib.mkOption { type = lib.types.str; default = "/var/log/aiplatform"; };
  };

  config = {
    nixpkgs.hostPlatform = node.platform;
    system.stateVersion = 6;
    # No system.primaryUser: nothing here is per-user; services run as the service account.

    # Nix is installed with the Determinate installer (tested under Maersk MDM, SPEC §14 #12).
    # Determinate manages its own daemon and nix.conf, so nix-darwin must not manage Nix.
    # Flakes are on by default; extra settings go to /etc/nix/nix.custom.conf.
    nix.enable = false;

    # Weekly garbage collection (nix.gc is unavailable when nix.enable = false).
    launchd.daemons.nix-gc.serviceConfig = {
      ProgramArguments = (import ../../lib/launchd.nix).waitForNix { } [
        "/nix/var/nix/profiles/default/bin/nix-collect-garbage" "--delete-older-than" "14d"
      ];
      StartCalendarInterval = [ { Weekday = 0; Hour = 3; Minute = 0; } ];
      StandardOutPath = "${config.platform.logDir}/nix-gc.log";
      StandardErrorPath = "${config.platform.logDir}/nix-gc.log";
    };

    # Node must stay up. VERIFY option names against the pinned nix-darwin (power module).
    power.sleep.computer = "never";
    power.restartAfterPowerFailure = true;

    # Let the GPU use most of the unified memory (default cap is lower). Re-applied at every boot.
    launchd.daemons.gpu-wired-limit.serviceConfig = {
      ProgramArguments = [
        "/usr/sbin/sysctl"
        "iogpu.wired_limit_mb=${toString (node.gpu_wired_limit_gb * 1024)}"
      ];
      RunAtLoad = true;
    };

    users.knownUsers = [ svcUser ];
    users.knownGroups = [ svcUser ];
    users.groups.${svcUser} = { gid = 471; description = "AI platform services"; };
    users.users.${svcUser} = {
      uid = 471;
      gid = 471;
      home = config.platform.stateDir;
      createHome = true;
      shell = "/usr/bin/false";
      isHidden = true;
      description = "AI platform services";
    };

    # Right after the service account is created and before launchd loads the jobs: a job whose log
    # file cannot be opened fails to spawn (EX_CONFIG), and one-shot jobs (model-fetch) never retry.
    # The log dir is world-traversable so provision.sh can follow progress without root.
    # Not recursive: the services create their contents as the service account, and the state dir is
    # also its home, where macOS adds protected Library/ folders that even root cannot traverse.
    system.activationScripts.users.text = lib.mkAfter ''
      mkdir -p ${config.platform.stateDir}/{events,prometheus,grafana,models,hf-home} ${config.platform.logDir}
      chown ${svcUser}:${svcUser} ${config.platform.stateDir} ${config.platform.stateDir}/{events,prometheus,grafana,models,hf-home} ${config.platform.logDir}
      chmod 0755 ${config.platform.logDir}
    '';
  };
}
