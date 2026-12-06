# Provisioning

Provisioning turns the stack's desired state (inventory, registries, services) into a running node.
It is **one swappable layer**: the stack knows nothing about how it is provisioned, and a
provisioning approach is accepted when it implements the contract below and the node passes the
contract tests in `contracts/`.

| Approach | Status |
|---|---|
| `nix/` — nix-darwin flake (Determinate Nix) | current |

Each approach lives in its own folder, owns its own tooling and CI, and reads only the stack files it
declares (for Nix: `nix/sources.nix`). Changes elsewhere in the repo never affect it.

## Provisioner contract (phase 1, one macOS node)

**Inputs (read-only, owned by the stack)**
- `inventory/*.toml` — nodes, teams, profiles
- `registry/models/*.toml` — models; only entries with `status = "active"` and `node = <this node>`
- `services/policy-service/policy_service/` — policy service package
- `services/gateway-adapter/litellm/` — `platform_hooks.py`, `platform_events.py`
- `services/model-fetch/model_fetch/` — downloads and verifies model weights

**Node settings**
- never sleeps; restarts after power failure
- `iogpu.wired_limit_mb = gpu_wired_limit_gb × 1024`, re-applied at every boot
- service account `_aiplatform` (no shell, no login); state in `/var/lib/aiplatform`, logs in
  `/var/log/aiplatform`, both owned by it
- weekly Nix/package garbage collection, or the approach's equivalent
- logs in `/var/log/aiplatform` rotated by size (compressed, bounded count) without restarting
  services: the engine would have to reload its model
- nothing runs as, or depends on, a personal account

**Services (all bound to 127.0.0.1, started at boot, restarted on failure)**

| Service | Port | Must be given |
|---|---|---|
| Model fetch (one-shot, at boot and after each change) | — | `python3 -m model_fetch.fetch --inventory <json> --node <node> --dir /var/lib/aiplatform/models --hf <hf CLI>`; `HF_HUB_DISABLE_TELEMETRY=1` |
| Engine: `llama-server` (llama.cpp ≥ the version the models need), one per active model | 8100, 8101, … in model-name order | waits for `<dir>/<model>/.verified-<revision>`; `--model <dir>/<model>/<model_file> --alias <engine_model_id> --host 127.0.0.1 --parallel <load.parallel> --kv-unified --kv-unified-per-slot <load.context_length> --metrics --no-webui`, plus `--model-draft <draft_file> --spec-type draft-mtp` when set |
| Policy service | 4010 | `INVENTORY_JSON` = path to the inventory as JSON (same shape as `tools/check_inventory.py --dump-json`), `POLICY_NODE`, `POLICY_HOST`, `POLICY_PORT` |
| Gateway (LiteLLM proxy) | 4000 | config: one `model_list` entry per alias of each active model → `openai/<engine_model_id>` at that model's engine port; `callbacks: platform_hooks.proxy_handler_instance`; `turn_off_message_logging: true`; `drop_params: true`. Env `POLICY_URL`, `OTLP_LOGS_URL`. Adapter files in the working directory |
| OTel Collector | 4318 (OTLP/HTTP) | file exporter to `/var/lib/aiplatform/events/`, Prometheus exporter on 8889 |
| Prometheus | 9090 | scrapes collector, node exporter (9100), itself, every engine's `/metrics` |
| Grafana | 3000 | auth proxy on header `Tailscale-User-Login`, login form off |
| Tailscale | — | `tailscale serve` HTTPS 443 → gateway, 8443 → Grafana; node tagged `tag:ai-node` |

**Refuse to deploy** when the active models exceed the node's memory or disk budget (same rule as
`tools/check_inventory.py`).

**Acceptance:** `tools/check.sh` passes for the inputs; `contracts/node` passes against the engine;
`contracts/gateway` passes against the gateway.
