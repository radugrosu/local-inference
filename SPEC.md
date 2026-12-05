# Local Inference Platform — Specification (POC part 1)

| | |
|---|---|
| Status | Draft v0.2 — 2026-12-04 (v0.2: POC split into phase 1 "models only" and phase 2 "workers on Mac A") |
| Scope | POC part 1: one Mac Studio (Mac A), one pilot team, normal (non-local-only) repositories |
| Source | `blueprint.html` (proposal) + design discussions; this spec records the choices actually made |
| Legend | **[D]** decided · **[B]** baseline — adopted for now, revisit if evidence says otherwise · **[O]** open (see §14) |

---

## 1. Goal

Engineers keep using their premium agent (Claude Code or GitHub Copilot) and can hand well-defined
tasks to **worker agents running on team-owned hardware with local models**. The worker's result comes
back as a git branch that the premium agent reviews and turns into a pull request.

The POC starts from an existing demo (Claude Code using a Qwen model on a DGX Spark through LM Studio
and LM Link) and turns it into something a dev team can adopt as a **package**: reproducible setup,
clear security boundaries, and measurement from day one.

### 1.1 In scope (POC part 1)
- One inference node: **Mac Studio A** (M5 Ultra, 256 GB RAM, ~910 GB free disk), Maersk-owned,
  MDM-enrolled, located in a team-accessible room. Admin rights, Nix, Tailscale and virtualization are
  assumed to be permitted. [D]
- Gateway, accounting and a first KPI dashboard.
- Config-as-code for the whole node (Nix).

POC part 1 runs in two phases: [D]

| Phase | Mac A runs | Agents run | Sections |
|---|---|---|---|
| **Phase 1 — models only** | inference engine + gateway, policy service, telemetry (no agents) | **on engineers' laptops**: the premium agent, delegating to local models through the gateway | §5.1–5.5, 5.10–5.14 |
| **Phase 2 — workers on Mac A** | the above + dispatch service and sandboxed worker VMs | premium agent on the laptop dispatches tasks to worker agents on Mac A | adds §5.6–5.9 |

### 1.2 Out of scope (POC part 1)
- **Local-only repositories.** In this workflow the premium agent sees the repo, so it cannot serve them. [D]
- Benchmark / evaluation harness (later step). [D]
- Mac Studio B, DGX Spark, exo / multi-node.
- Cloud sandboxes (AWS AgentCore), Databricks pipeline, remote MCP tools.
- Multi-team onboarding automation.
- LM Link (LM Studio's remote-model feature) — demo shortcut only, not part of the package. [D]

---

## 2. Principles

1. **Modular, swappable components.** Every component sits behind a contract built on open standards
   (OpenAI/Anthropic HTTP APIs, MCP, OIDC, OpenTelemetry, git). Replacing a product means writing an
   adapter, not redesigning. [D]
2. **Indirection.** Clients use names we own (`gw.<tailnet>`, model alias `coder`), never product or
   node names. [B]
3. **One source of truth.** A single config repo (inventory + registries + services) describes the
   desired state; machines are never changed by hand. [D]
   **Provisioning is a swappable layer** in that repo (`provisioning/<approach>/`, currently Nix). It
   implements the provisioner contract (`provisioning/README.md`), reads only the stack files it
   declares, and the stack never depends on it: validation and tests run without it. [D]
4. **Contract tests per boundary.** A replacement is accepted when it passes the same tests. [B]
5. **We own the data schema.** Components emit raw events into our schema; KPIs are computed
   downstream and can be recomputed over history. [B]
6. **The sandbox encloses the agent.** Agent loop, tools and workspace run together inside the worker
   sandbox; every path out is declared; anything inside the sandbox is assumed readable by the model. [B]
7. **Prefer identity over secrets.** Use network and OS identity where possible; keep the remaining
   secrets few, short-lived and outside the sandbox. [B]
8. **Open source / no-cost by default**, proprietary only where it clearly pays off. [B]

---

## 3. Terminology

| Term | Meaning |
|---|---|
| **Premium agent** | Claude Code or GitHub Copilot on the engineer's laptop, using premium models through the engineer's existing seat. Acts as the launcher. |
| **Worker agent** | A headless agent harness (e.g. OpenCode) driving a local model, running inside a worker VM. |
| **Harness** | The agent software (loop + tools) as opposed to the model. |
| **Worker VM** | A short-lived Linux VM on Mac A, one per task: the worker's sandbox. |
| **Dispatch service** | Our service on Mac A that queues tasks, creates worker VMs and holds task git refs. Not an agent. |
| **Dispatch MCP server** | Thin MCP server on the laptop exposing dispatch tools to the premium agent. |
| **Gateway** | The LLM gateway in front of the inference engine. Local models only. |
| **Policy service** | Our service deciding allow/deny and attaching attribution tags for the gateway. |
| **GitHub identity** | The account an action appears under on GitHub. In the POC this is always the engineer. |
| **Profile** | A named set of permissions for a session (POC: only `standard`). |

---

## 4. Architecture overview

```
 Engineer laptop                                        Mac Studio A
┌───────────────────────────────┐   tailnet    ┌──────────────────────────────────────────────────────────┐
│ Claude Code / Copilot         │──────────────│ macOS host (nix-darwin)                                  │
│  └─ dispatch MCP server (stdio)│  HTTPS + git │   llama-server per model (llama.cpp)  ← Metal GPU         │
│      ├─ dispatch API calls ────┼─────────────►│   Tailscale (tag:ai-node) + `tailscale serve`            │
│      └─ git push base / fetch  │              │   pf firewall · VM runtime · node exporter                │
│         result (engineer's git)│              │                                                          │
│ git push → GitHub (as engineer)│              │  ┌─ platform services (native → platform VM, see §5.3) ─┐ │
└───────────────────────────────┘              │  │ gateway · policy service · dispatch service          │ │
                                               │  │ OTel Collector · Prometheus · Grafana                 │ │
                                               │  └───────────────────────────────────────────────────────┘ │
                                               │  ┌─ worker VM (per task) ─┐  ┌─ worker VM ─┐  ...         │
                                               │  │ harness + /workspace   │  │             │              │
                                               │  │ no credentials         │  │             │              │
                                               │  └────────────────────────┘  └─────────────┘              │
                                               └──────────────────────────────────────────────────────────┘
 Phase 1: no dispatch service, no worker VMs, no dispatch MCP server — laptop agents call the gateway
          directly (§5.14).
 Allowed flows:  laptop → gateway / dispatch API / git endpoint / Grafana (tailnet only)
                 worker VM → gateway (+ package access, §14)      gateway → engine      all → OTel Collector
```

---

## 5. Components

Each component lists: responsibility · contract · POC choice · alternatives.

### 5.1 Inference node (Mac A host)
- **Responsibility:** run the inference engine on the GPU, host VMs, enforce host-level network rules.
- **Runs on the host:** inference engine, engine metrics exporter, node exporter, Tailscale, VM runtime,
  pf firewall rules. **No agent harness runs on the host.** [D]
- **Configuration:** nix-darwin from the config repo. Includes: no sleep, auto-restart after power
  loss, raised GPU memory limit (`iogpu.wired_limit_mb`), scheduled Nix garbage collection, macOS
  update window. [B]
- **Contract (node):** serves models over an OpenAI-compatible API (streaming, tool calls,
  `/v1/models`), exposes health and Prometheus metrics, listens only on internal interfaces. [B]

### 5.2 Inference engine
- **POC choice:** **llama.cpp `llama-server`** (GGUF, Metal), one process per active model, every
  setting a command-line flag declared by provisioning; version pinned independently of nixpkgs. [B]
  LM Studio was dropped on 2026-12-04: tested on a laptop, its prompt logging and JIT loading can only be
  switched off by editing an undocumented internal file of the running daemon (no CLI or documented
  setting), and the values did not reliably persist. It wraps the same open engines (llama.cpp, MLX),
  so nothing it adds is needed on a config-driven node.
- **Alternatives behind the same contract:** `mlx_lm.server` (MLX; multi-user serving to be tested),
  vLLM/SGLang (Linux/CUDA only).
- **Model weights** live outside the Nix store (`/var/lib/aiplatform/models/<model>/`): a fetch job
  downloads each active model at its pinned revision (`hf download --revision --include`), verifies
  every file (size + sha256) and only then marks it servable. Engines serve any model name they are
  sent; only the gateway enforces aliases.
- **Rules:** binds to localhost (phase 1) / the VM bridge interface (phase 2), never to the tailnet or
  all interfaces. LM Link is **not** enabled on Mac A. [D]
- **Inference queueing** (concurrent requests per loaded model) is the engine's responsibility.
- **Initial models (candidates, 2026-12-04):** Qwen3.8-Flash-Next Q6_K as `coder`, Qwen4-35B-A3B Q8_0
  as `exp-qwen4`; chosen on public benchmarks (§14 #3). Not both active at once (238 > 230 GB). [O]

### 5.3 Platform services placement
- **Phase 1 (only trusted callers — engineers via tailnet):** gateway, policy service, dispatch
  service, OTel Collector, Prometheus, Grafana run **natively on the host** under nix-darwin as
  launchd services, each as an unprivileged service user. [B]
- **Phase 2 (before the first worker VM runs):** gateway, policy service, collector, Prometheus and
  Grafana move into a **NixOS "platform" VM** defined by the same flake, so a compromised gateway
  cannot reach the host. The dispatch service stays on the host because it manages VMs. [B]

### 5.4 LLM gateway
- **Responsibility:** single endpoint for all local-model traffic; authentication, model aliases,
  routing, rate limits, request events.
- **Contract:**
  - Exposes OpenAI-compatible (and Anthropic-compatible) APIs at `https://gw.<tailnet>/`.
  - Resolves aliases (`coder`, `coder-next`, `exp-*`) to engine models.
  - Calls the policy service inline before routing; enforcement **fails closed**.
  - Emits one event per request to the OTel Collector out of band; emission **fails open**
    (buffered, never blocks inference).
  - Never logs prompt or completion content — metadata only.
- **Rule:** the gateway has **no premium providers configured, ever.** [D]
- **POC choice:** **LiteLLM** (pinned version), with **agentgateway** as the evaluated alternative. [O]
- **Custom logic:** a thin adapter only (LiteLLM: a ~50-line Python hook; agentgateway: ext_authz +
  OTel config). All logic lives in the policy service and downstream accounting. [B]

### 5.5 Policy service
- **Responsibility:** given a request's caller and metadata, return `allow + tags` or `deny + reason`.
- **Inputs:** caller identity (see §5.10), requested alias, headers (`X-Task-Id`, `X-Repo`, `X-Task-Class`).
- **Rules (POC):** caller is a known engineer or a running task's worker VM; alias allowed for the
  profile; per-engineer concurrency / rate limit.
- **Tags attached:** `user`, `team`, `tier`, `node`, `task_id`, `repo`, `harness`, `profile`.
- **Implementation:** small stateless HTTP service (language [O]); decision cache ~60 s; quota counters
  in memory (POC) or Redis (later).

### 5.6 Dispatch (launcher) — phase 2
The premium agent is the launcher. [D]

**5.6.1 Dispatch MCP server (laptop)**
- stdio MCP server, works with both Claude Code and Copilot.
- Uses the engineer's own git setup to push the base branch to Mac A and fetch results.
- Calls the dispatch API on Mac A over the tailnet.

| Tool | Input | Output |
|---|---|---|
| `dispatch_task` | repo path, base ref, plan (text or path in repo), optional: harness, model alias, timeout | `task_id` |
| `task_status` | `task_id` | `queued \| running \| needs_input \| done \| failed \| cancelled`, progress summary |
| `task_result` | `task_id` | fetches `refs/tasks/<id>/result` into a local branch `agent/<id>`; returns summary, questions (if any), stats |
| `task_cancel` | `task_id` | final status |
| `task_list` | — | the engineer's tasks |

**5.6.2 Dispatch service (Mac A host)**
- Owns the **task queue** (tasks waiting for a worker slot within the memory budget).
- Hosts a **git endpoint** (bare repository per repo) reachable from the tailnet; accepts pushes only
  to `refs/tasks/<id>/base` from engineers.
- Task lifecycle: `queued → provisioning → running → (done | needs_input | failed | timeout) → cleanup`.
  1. Create workspace by cloning `refs/tasks/<id>/base` from the local bare repo.
  2. Create the worker VM with the workspace mounted, the session config and the task plan.
  3. Monitor; enforce timeout and resource limits.
  4. On exit, read new commits from the workspace into `refs/tasks/<id>/result`.
  5. Destroy the VM; keep workspace until the result is fetched or for N days (disk budget).
- **Fails closed:** a task never runs outside a worker VM.
- **No interactive questions in v1:** if the worker needs input it writes `QUESTIONS.md`, exits with
  `needs_input`; the premium agent answers by dispatching a follow-up task on top of the result.

### 5.7 Worker sandbox (worker VM) — phase 2
- **One Linux VM per task**, built from a NixOS image defined in the flake (harness, toolchains,
  pinned versions). [B]
- **Runtime:** Apple `container` or a Virtualization.framework-based VM runner. [O]
- **Resources:** default 4 vCPU / 12 GB RAM, configurable per task within the budget (§8).
- **Workspace:** only the task's workspace directory is shared into the VM. No host home directory, no
  SSH agent forwarding, no port forwards to the host.
- **Credentials:** none except a per-task gateway token (§5.10). No git credentials. [B]
- **Network (deny by default):**
  - allowed: gateway (via platform VM / host bridge)
  - allowed: package access — **mechanism open** (§14)
  - denied and logged: engine directly, host services, other VMs, everything else
- **Contract test (run from inside the VM):** reach a non-listed host, the engine directly, the host,
  another VM, read a host path → all must fail and be logged.

### 5.8 Worker harness — phase 2
- **Contract:**
  - headless run: task plan in, commits + exit status + summary out
  - configurable OpenAI/Anthropic-compatible `baseURL` (the gateway) and model alias
  - reliable tool calling with the chosen local model
  - session sharing, auto-update and telemetry to third parties disabled
  - sends `X-Task-Id` header (or equivalent) on model calls
- **POC choice:** **OpenCode** (`opencode run` / `opencode serve`). [B]
- **Alternatives:** Codex CLI; Claude Code pointed at the gateway (comparison baseline).
- Final choice is a harness × model decision once the eval harness exists.

### 5.9 Git flow (phase 2, "option A")
In phase 1 there is no special git flow: laptop agents work in the engineer's checkout and the
engineer pushes as usual.

```
laptop  : dispatch_task → git push <base> → mac-a:refs/tasks/<id>/base         (engineer's identity, tailnet)
mac-a   : clone base → worker VM commits locally → refs/tasks/<id>/result
laptop  : task_result → git fetch → branch agent/<id> → premium agent reviews
laptop  : engineer/premium agent pushes agent/<id> to GitHub and opens the PR  (engineer's GitHub identity)
```
- **Mac A holds no GitHub credentials.** Workers hold no git credentials. [B]
- **Attribution:** worker commits carry trailers added by the dispatch service:
  `Agent-Task: <id>`, `Agent-Harness: opencode@<ver>`, `Agent-Model: <alias>/<model>@<rev>`. [B]
- Commit author for worker commits: a fixed identity (e.g. `Local Worker <local-worker@noreply>`),
  committer = engineer on push. Compatibility with commit-signing / branch rules is open (§14).
- **Later (package / beta):** a GitHub App lets the dispatch service push `agent/*` branches and open
  PRs without a laptop, with an allow-list of repos and operations, an audit job and branch
  protection requiring human review (pattern from Strands Factory).

### 5.10 Network and identity
- **Network:** Tailscale on the Mac A host, tag `tag:ai-node`. [B] Headscale (with Entra OIDC) is
  the fallback if the SaaS is not approved.
- **ACL (POC):**
  - `group:pilot` → `tag:ai-node:443` (gateway via `tailscale serve`), dispatch API, git endpoint, Grafana
  - nothing else; Tailscale SSH for admins only
- **Engineer identity:** taken from Tailscale identity headers added by `tailscale serve`
  (`Tailscale-User-Login`); the gateway/dispatch service trusts them only on requests arriving through
  `serve`. No API keys on laptops. [B]
- **Worker identity:** the dispatch service registers each task's VM address and issues a
  per-task gateway token valid only for that task's lifetime; the policy service checks both. [B]

### 5.11 Telemetry and KPIs
- **Intake:** OpenTelemetry Collector on Mac A is the single entry point. [B]
- **Schema:** OTel GenAI semantic conventions + our attributes
  (`team`, `tier`, `node`, `user`, `task_id`, `repo`, `harness`, `profile`, `model_alias`). [B]
- **Event sources (POC):**

| Source | Events / metrics |
|---|---|
| Gateway | per request: alias, model, input/output tokens (from the engine), TTFT, duration, status, tags |
| Engine exporter | loaded models, queue depth, throughput, memory |
| Node exporter | CPU, memory, disk, thermals |
| Dispatch service | task lifecycle events, durations, outcome, resource use |
| Worker VMs | denied network attempts |
| Premium side (baseline) | Claude Code OTel export, Copilot metrics API |

- **Storage (POC):** raw events as rotated JSONL on disk (source of truth, retention limit) +
  Prometheus for metrics; Grafana dashboards. Later: S3 → Databricks.
- **Cost:** tokens are stored, cost is computed in the KPI layer from a dated **price table**
  (shadow price of the premium model a local call replaces).
- **POC KPIs:** utilization, latency under load (TTFT p50/p95, queue wait), tasks per engineer and
  outcomes, local tokens and avoided spend, adoption. Quality vs premium comes with the eval harness.

### 5.12 Config repo and change management
- **Layout:**
```
inventory/          nodes, teams, profiles, budgets
registry/models/    one file per model (source, revision, sha256, format, engine, node, memory, aliases)
registry/mcp/       (empty in POC)
services/           gateway adapter, policy service, dispatch service, dispatch MCP server
contracts/          contract specs + tests per boundary
schema/             telemetry event schema, price table
tools/              validator, stack checks (tools/check.sh, plain Python)
images/             platform VM, worker VM (phase 2)
provisioning/       provisioner contract (README.md) + one folder per approach
  nix/              current: flake, sources.nix (declared inputs), hosts/, modules/
```
- **Every change is a PR** with automated checks: schema validation, memory and disk budget per node,
  pinned sources and hashes, model formats (`safetensors`/`gguf`/MLX only — no pickle), contract tests.
- **CI:** stack checks run on every PR without any provisioning tool; each provisioning approach has
  its own workflow, triggered only by its folder and its declared inputs.
- **Deploy (Nix approach):** `darwin-rebuild` (host), `nixos-rebuild` / image rebuild (VMs). Rollback via Nix generations.
- **Models:** enter as `exp-*`, promoted to production aliases (`coder`) by PR; canary via `coder-next`.
- Worker agents cannot modify the config repo (no credentials for it).

### 5.13 Secrets

| Secret | POC status | Handling |
|---|---|---|
| Laptop → gateway / dispatch API key | **none** | Tailscale identity headers |
| Per-task worker gateway token | needed (phase 2) | minted by dispatch service, task lifetime, never persisted |
| Gateway → engine key | optional | engine bound to internal interface only |
| GitHub credentials on Mac A | **none** | option A git flow |
| Hugging Face token | only for gated models | sops-nix / agenix |
| Tailscale enrolment key | once | single-use |
| Grafana admin, LiteLLM master key / Postgres (if used) | needed | generated at deploy, sops-nix / agenix |

### 5.14 Laptop integration — phase 1
- **Responsibility:** let the engineer's agent on the laptop use local models on Mac A, through the
  gateway only.
- **Delegation mechanism:** how the premium agent hands work to a local model on the laptop. [O]
  Candidates, all pointed at `gw.<tailnet>` (never at the engine, never via LM Link):
  - a Claude Code subagent / skill that runs a second headless agent process with its base URL set to
    the gateway (e.g. `claude -p` against the gateway's Anthropic-compatible API, or `opencode run`)
  - an MCP tool `ask_local_model` for text-only subtasks (no tools on the local side)
  - **not allowed:** a router proxy mixing premium and local traffic behind one base URL
- **Laptop package (v0):** the subagent/skill or MCP definition, the gateway URL, and the headers
  for attribution (`X-Repo`, `X-Task-Class`); delivered as files in the config repo, installed by a
  script. Copilot equivalent defined once the Claude Code path works.
- **No secrets on laptops:** identity comes from Tailscale (§5.10).
- **Accepted phase-1 risk:** a local-model agent on the laptop runs with the engineer's privileges and
  is protected only by its permission prompts. Acceptable for normal repos during the pilot;
  removed in phase 2 by moving local-model agents into worker VMs.

---

## 6. Security model

- **Trust boundaries:** laptop (engineer, trusted) · Mac A host (trusted, minimal) · platform VM
  (semi-trusted, exposed to workers) · worker VMs (**untrusted** — run model-chosen commands).
- **Phase 1:** only engineers (via the tailnet) reach Mac A; no untrusted code runs there. Agents on
  laptops follow the engineer's normal permission settings (accepted risk, §5.14). The rules below
  apply in full from phase 2.
- **Rules:**
  1. Agent loop, tools and workspace run inside the worker VM.
  2. Every outbound path is declared per profile; the default is deny; denials are logged.
  3. Inference is an outbound path too: the gateway serves local models only.
  4. Nothing from the laptop is mounted or forwarded into a worker VM.
  5. Workers hold no long-lived credentials.
  6. Approvals sit at the boundary: work inside the VM runs freely; publishing (PR) is done by the
     engineer / premium agent.
  7. Prompt and completion content is never logged centrally.
- **Session profile (POC — one profile):**
```yaml
profile: standard
channels:
  inference: [gw.internal]
  packages:  TBD (§14)
  git:       none        # results leave via the dispatch service, not the network
  tools:     []          # no remote MCP tools in POC
credentials: [task-gateway-token]
```

---

## 7. End-to-end workflow

### 7.1 Phase 1
1. Engineer works with Claude Code / Copilot on a repo as usual.
2. For suitable subtasks, the premium agent delegates through the laptop package (§5.14): a local
   agent process or tool on the laptop calls `coder` at `gw.<tailnet>`.
3. The gateway identifies the engineer from Tailscale, tags and routes the request, emits an event.
4. Results land in the engineer's working copy; the engineer reviews, commits and pushes as usual.

### 7.2 Phase 2
1. Engineer works with Claude Code / Copilot on a repo; together they write a plan (e.g. `plans/x.md`).
2. Premium agent calls `dispatch_task(repo, base=HEAD, plan=plans/x.md)`.
3. MCP server pushes HEAD to `mac-a:refs/tasks/<id>/base`, calls the dispatch API → `task_id`.
4. Dispatch service queues the task, then creates a worker VM with the workspace.
5. The harness works through the plan, calling `coder` via the gateway; commits locally.
6. On exit, the dispatch service stores the commits as `refs/tasks/<id>/result`, adds trailers,
   destroys the VM, emits task events.
7. Premium agent polls `task_status`, then calls `task_result` → local branch `agent/<id>`.
8. Premium agent reviews the diff, runs tests locally if needed, asks for fixes (follow-up task) or
   hands back to the engineer.
9. Engineer pushes and opens the PR on GitHub.

---

## 8. Resource budgets (Mac A)

| Memory consumer | Budget |
|---|---|
| macOS + host services | ~16 GB |
| Platform VM (phase 2) | 8 GB |
| Worker VMs (phase 2) | 2–3 × 12 GB ≈ 24–36 GB (max concurrent workers = inventory setting) |
| Models + KV cache | ~190 GB (phase 1: up to ~230 GB, no VMs) |

| Disk consumer (of ~910 GB) | Budget |
|---|---|
| macOS, apps, updates | ~100 GB |
| Nix store (with GC) | ~50 GB |
| VM images, workspaces, package caches | ~100–150 GB |
| Telemetry (with retention) | ~20 GB |
| Reserve | ~50 GB |
| **Models** | **~550–600 GB** (one format per model; production + max 2 experiments) |

Both budgets are enforced by CI checks on the inventory and model registry.

---

## 9. Operations
- **Updates:** macOS updates in a scheduled window; Nix pins everything else; no auto-updates of
  engine, gateway or harness.
- **Monitoring:** Grafana alerts for engine down, gateway errors, disk > 85 %, memory pressure, stuck
  tasks. Alerts go to the POC owner.
- **Backups:** config repo (git); telemetry JSONL copied off the node periodically; nothing else on
  the node is irreplaceable (models are re-downloadable by hash).
- **Failure policy:** policy service down → gateway denies (fail closed); collector down → events
  buffered (fail open); dispatch service down → no new tasks, running VMs time out and are cleaned up
  on restart.
- **Break-glass:** an admin can stop all worker VMs and disable dispatch with one command.

---

## 10. Milestones (POC part 1)

| # | Milestone | Done when |
|---|---|---|
**Phase 1 — models only**

| # | Milestone | Done when |
|---|---|---|
| **M0** | **Prep** — config repo skeleton; premium usage baseline started (Claude Code OTel / Copilot metrics); answer the demo-mechanism question | Repo exists, baseline data flowing |
| **M1** | **Node + engine** — nix-darwin host config, llama-server + model fetch, model registry with `coder`, Tailscale + ACL, exporters | `coder` answers over localhost; host rebuilt from the flake on a clean checkout |
| **M2** | **Gateway, policy, telemetry** — gateway (native), policy service, `tailscale serve`, OTel Collector, Prometheus, Grafana v0 | Engineer calls `gw.<tailnet>` with no API key; request appears in Grafana with correct user tag; engine unreachable from the tailnet |
| **M3** | **Laptop integration** — delegation mechanism chosen, laptop package v0 (Claude Code first, then Copilot), attribution headers | Claude Code on a pilot laptop delegates a subtask to `coder` via the gateway; it shows in Grafana with user and repo tags |
| **M4** | **Phase 1 pilot use** — daily use by the team, KPI review, runbook | Phase-1 exit criteria met (§14) |

**Phase 2 — workers on Mac A**

| # | Milestone | Done when |
|---|---|---|
| **M5** | **Worker sandbox** — NixOS worker image, VM lifecycle, network rules, package access, per-task token; platform services moved into the platform VM | Sandbox contract test passes; a harness inside a VM completes a scripted task through the gateway |
| **M6** | **Dispatch** — dispatch service, git endpoint, dispatch MCP server, trailers | Claude Code (and Copilot) dispatch a task and receive a reviewable `agent/<id>` branch end-to-end |
| **M7** | **Phase 2 pilot use + hardening** — local-model agents move from laptops into worker VMs; packaging notes for other teams | Phase-2 exit criteria met (§14) |

---

## 11. Changes relative to the blueprint
- Nodes run only the engine and exporters; no OpenCode/Herdr on nodes.
- A gateway and policy service are added in front of the nodes.
- Laptops run Claude Code or Copilot only; OpenCode is a worker harness inside sandboxes.
- Premium agent is the launcher via a dispatch MCP tool; local workers run in VMs on the node.
- Prometheus/Grafana run in the platform services, not on an inference node.
- Engines: llama-server as the starting engine (LM Studio evaluated and dropped), swappable; LM Link not used.
- Provisioning with Nix instead of scripts/MDM profiles alone.
- Local-only repositories are out of scope for this workflow.

---

## 12. Deferred (later phases)
Benchmark / eval harness and model promotion gate · Mac B, DGX Spark, exo · cloud worker sandboxes
(AgentCore or alternatives) · GitHub App for laptop-free tasks · remote MCP tools via agentgateway ·
Databricks data products · Entra-based tokens (beyond Tailscale identity) · local-only repository
workflow · multi-team packaging and onboarding.

---

## 13. Reference decisions
- Gateway never holds premium providers (avoids silent fallbacks to premium, a second billing path,
  high-value keys on the node, mixed KPIs).
- Engine runs on the host because Linux VMs on macOS have no Metal GPU access.
- Platform services leave the host before untrusted workers exist (the gateway is the service workers
  can reach).
- Accounting is out of band; enforcement inline.

---

## 14. Open decisions and questions

| # | Topic | Options / note |
|---|---|---|
| 0 | **Phase 1 delegation mechanism** | how the laptop agent hands work to `coder`: subagent/skill running a headless agent against the gateway vs `ask_local_model` MCP tool (§5.14); informed by #9 |
| 1 | Package access for workers (phase 2) | corporate artifact proxy (if available) · caching proxy on Mac A · allow-listed public registries |
| 2 | Gateway product | LiteLLM (baseline) vs agentgateway — decided by gateway contract test in M2 |
| 3 | Initial model(s) | candidates: Qwen3.8-Flash-Next (best independent coding scores; Qwen Community License → sign-off) and Qwen4-35B-A3B (Apache-2.0, faster, fewer hallucinations, released 2026-12-03). Evaluate one at a time on Mac A; decide with the eval harness |
| 4 | Worker VM runtime | Apple `container` vs Virtualization.framework runner |
| 5 | Policy / dispatch service language | e.g. Python or Go |
| 6 | Commit signing / branch rules | do target repos require signed commits or verified authors? affects worker commit authorship |
| 7 | Tailscale approval | confirm with Security; Headscale + Entra as fallback |
| 8 | Prompt logging policy | confirm "metadata only" with Security |
| 9 | Demo mechanism | how the current demo delegates to Qwen (informs M0 migration) |
| 10 | POC exit criteria | define numbers per phase — phase 1: e.g. weekly active engineers, share of delegated subtasks accepted, TTFT p95 under load; phase 2: tasks/week, task success rate, zero sandbox escapes |
| 11 | Max concurrent workers | start at 2, tune from memory metrics |
| 12 | **Nix under Maersk MDM** | to be tested, not assumed (we test rather than ask IT). Known from the laptop probe: Jamf Pro, CrowdStrike Falcon, Akamai ETP proxy, Zscaler certificate for MaerskNet, no Santa, local admin. Tests: `tools/mdm-probe.sh` before/after, `provisioning/nix/tests/nix-mdm-test.sh` after installing Nix (on and off MaerskNet), reboot, 24 h, one macOS update, clean uninstall; nix-darwin settings that overlap MDM added one at a time. Also test Tailscale next to Akamai ETP. Outcome decides whether laptops get a Nix install path. **Results 2026-12-04 (laptop, off MaerskNet):** Determinate Nix 3.24.4 installs and works (needs elevated privileges); cache downloads, source builds and sandboxed builds pass; no Jamf events, no CrowdStrike kills; Mac A system closure builds. GitHub API is rate-limited on the shared corporate egress IP → inputs pinned via `provisioning/nix/update-inputs.sh`. Grafana has no darwin binary in the cache → slow source build. nix-darwin activation of the test config (`provisioning/nix#test-laptop`) succeeded; shells still find Nix. Pending: reboot, 24 h, MaerskNet, overlapping settings, Tailscale, macOS update, uninstall |
| 13 | **Deploy model for Mac A** | users are not in sudoers (temporary elevation required), so `darwin-rebuild switch` by hand needs elevation on every deploy. Options: elevate per deploy (pilot) · a root launchd job on Mac A that pulls `main` and applies it (GitOps pull) |
| 14 | Grafana packaging on macOS | no cached darwin build → long source build per nixpkgs bump. Options: keep a local binary cache · run Grafana in the platform VM (Linux, cached) · pin to a cached revision |
