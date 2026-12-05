# Nix provisioning

Implements `../README.md` with nix-darwin. Everything Nix-specific lives in this folder.

| Path | What |
|---|---|
| `flake.nix`, `flake.lock` | Entry point; inputs pinned to exact commits |
| `sources.nix` | **The only stack files Nix reads.** Anything not listed cannot affect a build |
| `lib/inventory.nix` | Reads the inventory TOML into Nix values |
| `hosts/mac-a/` | Mac Studio A = the modules below + its inventory entry |
| `hosts/test-laptop/` | Test-only config for the MDM coexistence test (SPEC §14 #12) |
| `modules/darwin/` | base, tailscale, model-fetch, engine-llama-server, policy service, gateway, telemetry |
| `pkgs/llama-cpp.nix` | llama.cpp pinned independently of nixpkgs (bump instructions inside) |
| `provision.sh` | **Provision a node end to end** (install Nix, check, deploy, verify); see `runbooks/m1-mac-a.md` |
| `update-inputs.sh` | Bump nixpkgs / nix-darwin without the GitHub API (rate-limited egress IP) |
| `tests/nix-mdm-test.sh` | Functional test of Nix on a managed Mac |

Commands, from the repo root:
```bash
nix eval --raw ./provisioning/nix#darwinConfigurations.mac-a.config.system.build.toplevel.drvPath
nix build ./provisioning/nix#darwinConfigurations.mac-a.system          # build, don't activate
sudo darwin-rebuild switch --flake ./provisioning/nix#mac-a              # on Mac A
sudo darwin-rebuild switch --rollback
provisioning/nix/update-inputs.sh
```

The build refuses a configuration whose active models exceed the node's memory or disk budget.

Nix only sees files tracked by git: `git add` new files first. Evaluation reads the git tree, but
derivations depend only on `sources.nix`. Verified 2026-12-04: editing `SPEC.md` and a test file left
the Mac A system hash unchanged, and editing `inventory/nodes.toml` changed it.
