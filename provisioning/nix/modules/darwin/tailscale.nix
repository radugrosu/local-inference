# Tailscale on the host + publishing services to the tailnet with `tailscale serve` (SPEC.md §5.10).
# `serve` proxies tailnet requests to the local services and adds verified identity headers
# (Tailscale-User-Login) that the gateway, policy service and Grafana rely on. Services themselves
# listen on 127.0.0.1 only. HTTPS needs the tailnet's HTTPS certificates (an admin setting); without
# them, plain HTTP over the tailnet (still WireGuard-encrypted end to end) on other ports.
# ACL intent lives in network/tailscale-policy.hujson.
{ config, lib, pkgs, node, nodeName, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  cfg = config.platform.tailscale;
  scheme = if cfg.https then "https" else "http";
  # tailnet port -> local service
  published = {
    ${toString cfg.ports.gateway} = config.platform.gateway.port;
    ${toString cfg.ports.grafana} = config.platform.grafana.port;
  };
  # The whole serve config, applied every time: `serve --bg` persists in tailscaled, so without the
  # reset a mode or port change would leave the old entries published. Fails while logged out;
  # provision.sh re-runs it after joining.
  serveScript = pkgs.writeShellScript "tailscale-serve" ''
    set -eu
    ${cfg.cli} serve reset
    ${lib.concatStrings (lib.mapAttrsToList (tailnetPort: localPort: ''
      ${cfg.cli} serve --bg --${scheme}=${tailnetPort} http://127.0.0.1:${toString localPort}
    '') published)}
    ${cfg.cli} serve status
  '';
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
    https = lib.mkOption {
      type = lib.types.bool;
      default = node.tailscale_https or true;
      description = "Publish over HTTPS (needs the tailnet's HTTPS certificates) or plain HTTP.";
    };
    ports = {
      gateway = lib.mkOption { type = lib.types.port; default = if cfg.https then 443 else 80; };
      grafana = lib.mkOption { type = lib.types.port; default = if cfg.https then 8443 else 8080; };
    };
    cli = lib.mkOption {
      type = lib.types.str;
      default = "${pkgs.tailscale}/bin/tailscale";
      description = "tailscale CLI (e.g. /Applications/Tailscale.app/Contents/MacOS/Tailscale when MDM-installed).";
    };
  };

  config = {
    services.tailscale.enable = cfg.manageDaemon;
    launchd.daemons.tailscale-serve.serviceConfig = {
      ProgramArguments = launchdLib.waitForNix { } [ "${serveScript}" ];
      RunAtLoad = true;
      StandardOutPath = "${config.platform.logDir}/tailscale-serve.log";
      StandardErrorPath = "${config.platform.logDir}/tailscale-serve.log";
    };
  };
}
