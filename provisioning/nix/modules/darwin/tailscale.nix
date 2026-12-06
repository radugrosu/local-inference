# Tailscale on the host + publishing services to the tailnet with `tailscale serve` (SPEC.md §5.10).
# `serve` terminates HTTPS and adds verified identity headers (Tailscale-User-Login) that the
# policy service and Grafana rely on. Services themselves listen on 127.0.0.1 only.
# ACL intent lives in network/tailscale-policy.hujson.
{ config, lib, pkgs, node, nodeName, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  cfg = config.platform.tailscale;
  serveDaemon = httpsPort: localPort: {
    serviceConfig = {
      ProgramArguments = launchdLib.waitForNix { } [
        cfg.cli "serve" "--bg" "--https=${toString httpsPort}" "http://127.0.0.1:${toString localPort}"
      ];
      RunAtLoad = true;
      StandardOutPath = "${config.platform.logDir}/tailscale-serve.log";
      StandardErrorPath = "${config.platform.logDir}/tailscale-serve.log";
    };
  };
in
{
  options.platform.tailscale = {
    manageDaemon = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Run tailscaled from Nix. Set false if MDM installs the Tailscale app instead.";
    };
    hostname = lib.mkOption {
      type = lib.types.str;
      default = node.tailscale_hostname or nodeName;
      description = "Name on the tailnet (inventory tailscale_hostname); provision.sh joins with it.";
    };
    tag = lib.mkOption {
      type = lib.types.str;
      default = node.tailscale_tag;
      description = "ACL tag the node joins with (inventory tailscale_tag).";
    };
    cli = lib.mkOption {
      type = lib.types.str;
      default = "${pkgs.tailscale}/bin/tailscale";
      description = "tailscale CLI (e.g. /Applications/Tailscale.app/Contents/MacOS/Tailscale when MDM-installed).";
    };
  };

  config = {
    services.tailscale.enable = cfg.manageDaemon;
    launchd.daemons.tailscale-serve-gateway = serveDaemon 443 config.platform.gateway.port;
    launchd.daemons.tailscale-serve-grafana = serveDaemon 8443 config.platform.grafana.port;
  };
}
