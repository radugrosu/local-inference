# The ONLY files outside provisioning/nix/ that the Nix provisioning reads.
# Builds depend on these and nothing else: a change anywhere else in the repo (docs, tests, other
# services, schemas, …) leaves every derivation, and therefore the deployed system, unchanged.
# Keep in sync with the `paths:` filter in .github/workflows/provisioning-nix.yml.
{ lib }:
let
  repo = ../..;
  fs = lib.fileset;
in
{
  # Read at evaluation time (TOML → Nix values); see lib/inventory.nix.
  inventory = repo + "/inventory";
  modelRegistry = repo + "/registry/models";

  # Copied into the store and run on the node. Package directories only: no tests, no READMEs.
  policyService = fs.toSource {
    root = repo + "/services/policy-service";
    fileset = repo + "/services/policy-service/policy_service";
  };
  modelFetch = fs.toSource {
    root = repo + "/services/model-fetch";
    fileset = repo + "/services/model-fetch/model_fetch";
  };
  gatewayAdapter = fs.toSource {
    root = repo + "/services/gateway-adapter/litellm";
    fileset = fs.unions [
      (repo + "/services/gateway-adapter/litellm/platform_auth.py")
      (repo + "/services/gateway-adapter/litellm/platform_hooks.py")
      (repo + "/services/gateway-adapter/litellm/platform_events.py")
    ];
  };
}
