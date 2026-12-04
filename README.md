# Local inference platform

Config repo for the local inference POC: team-owned hardware serves local models next to
Claude Code / Copilot. **SPEC.md** is the specification; `blueprint.html` is the original proposal.

Everything about the platform's desired state lives here. Machines are never changed by hand:
change a file, open a PR, CI checks it, deploy from `main`.

## Layout

| Path | What |
|---|---|
| `inventory/` | Nodes (hardware, budgets), teams (members), profiles (allowed aliases) |
| `registry/models/` | One TOML file per model: pinned source, memory/disk, aliases |
| `registry/mcp/` | MCP servers (empty in the POC) |
| `services/policy-service/` | Allow/deny + attribution tags for the gateway (Python, stdlib) |
| `services/gateway-adapter/litellm/` | The only LiteLLM-specific code: hook + event encoding |
| `services/dispatch/`, `images/` | Phase 2 placeholders |
| `contracts/` | Contract specs + tests per boundary (node, gateway) |
| `schema/` | Telemetry event schema, shadow price table |
| `network/` | Tailnet policy intent |
| `laptop/` | Phase 1 laptop integration (delegation mechanism still open) |
| `tools/` | Inventory/budget validator, `check.sh`, MDM probe |
| `provisioning/` | Provisioner contract + one folder per approach; `provisioning/nix/` is current |

The stack does not depend on how it is provisioned. Provisioning reads only the files it declares
(`provisioning/nix/sources.nix`) and has its own CI workflow; see `provisioning/README.md`.

## Common tasks

```bash
# Validate inventory + run unit tests (Python 3.11+, or 3.9+ with `pip install tomli`)
tools/check.sh

# Deploy Mac A (on Mac A, from a checkout of main) -- Nix approach
sudo darwin-rebuild switch --flake ./provisioning/nix#mac-a

# Node contract tests (on Mac A)
NODE_BASE_URL=http://127.0.0.1:1234/v1 NODE_MODEL=<engine_model_id> \
  python3 -m unittest contracts/node/test_node_contract.py -v
```

## First-time setup of Mac A (M1)
1. Install Nix with the Determinate installer (tested under our MDM, SPEC §14 #12).
2. Install LM Studio for the admin user; confirm the headless server command
   (`provisioning/nix/modules/darwin/engine-lmstudio.nix`).
3. Set `admin_user` in `inventory/nodes.toml`, pin the first model in `registry/models/`, set it `active`.
4. Deploy (above), then `tailscale up` and apply `network/tailscale-policy.hujson`.
5. Run the node contract tests.

## Status
Skeleton (M0). Python parts are unit-tested. The Mac A nix-darwin configuration evaluates and builds
on a laptop; it has not been activated on Mac A yet.
Open TODOs are marked `TODO(Mx)` in the code.
