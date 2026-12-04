{
  # Nix provisioning for the local inference stack. One provisioning approach among possible others:
  # it implements provisioning/README.md (the provisioner contract) and reads only the repo files
  # listed in sources.nix. Stack validation and tests do not live here (see tools/check.sh).
  description = "Local inference platform: Nix provisioning (nix-darwin) for the inference nodes.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, nix-darwin, ... }:
    let
      lib = nixpkgs.lib;
      sources = import ./sources.nix { inherit lib; };
      inventory = import ./lib/inventory.nix { inherit lib sources; };
      systems = [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # Mac Studio A: inference node + platform services (phase 1: services run natively).
      # Deploy on the node, from the repo root:  darwin-rebuild switch --flake ./provisioning/nix#mac-a
      darwinConfigurations.mac-a = nix-darwin.lib.darwinSystem {
        specialArgs = {
          inherit inventory sources;
          nodeName = "mac-a";
          node = inventory.nodes.mac-a;
        };
        modules = [ ./hosts/mac-a ];
      };

      # Test-only: nix-darwin vs MDM coexistence on a managed laptop (SPEC §14 #12).
      #   sudo TEST_USER=$(id -un) darwin-rebuild switch --impure --flake ./provisioning/nix#test-laptop
      darwinConfigurations.test-laptop = nix-darwin.lib.darwinSystem {
        specialArgs.testUser =
          let u = builtins.getEnv "TEST_USER"; in if u == "" then "CHANGEME" else u;
        modules = [ ./hosts/test-laptop ];
      };

      # The inventory as the JSON file the policy service reads:
      #   nix build ./provisioning/nix#inventory-json && cat result
      packages = forAllSystems (pkgs: {
        inventory-json = pkgs.writeText "inventory.json" (builtins.toJSON inventory);
      });
    };
}
