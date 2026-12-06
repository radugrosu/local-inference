# Mac Studio A — phase 1: inference engine + platform services running natively (SPEC.md §5.1, §5.3).
{ ... }:
{
  imports = [
    ../../modules/darwin/base.nix
    ../../modules/darwin/tailscale.nix
    ../../modules/darwin/model-fetch.nix
    ../../modules/darwin/engine-llama-server.nix
    ../../modules/darwin/policy-service.nix
    ../../modules/darwin/gateway-litellm.nix
    ../../modules/darwin/telemetry.nix
    ../../modules/darwin/log-rotate.nix
  ];
}
