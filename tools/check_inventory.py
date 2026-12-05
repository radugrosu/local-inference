#!/usr/bin/env python3
"""Validate inventory and model registry (SPEC.md §5.12, §8).

Run:  python3 tools/check_inventory.py [--root .] [--dump-json]
Exit code 1 when any error is found. Warnings never fail the check.
Requires Python 3.11+ (tomllib) or the `tomli` package.
"""
import argparse
import fnmatch
import json
import os
import re
import sys
from typing import Dict, List, Tuple

try:
    import tomllib  # Python 3.11+
except ModuleNotFoundError:  # pragma: no cover - fallback for older Pythons
    import tomli as tomllib  # type: ignore

ALLOWED_FORMATS = {"mlx", "gguf", "safetensors"}
ALLOWED_STATUS = {"draft", "active", "retired"}
ALLOWED_ENGINES = {"lmstudio", "llama-server", "mlx-lm", "vllm"}
MODEL_REQUIRED = ["status", "node", "engine", "format", "source", "revision",
                  "engine_model_id", "aliases", "disk_gb", "memory"]
REVISION_RE = re.compile(r"^[0-9a-f]{7,40}$")
EXPERIMENTAL_PREFIX = "exp-"


def load_inventory(root: str) -> Dict:
    def read(path: str) -> Dict:
        with open(path, "rb") as f:
            return tomllib.load(f)

    inv = {
        "nodes": read(os.path.join(root, "inventory", "nodes.toml")).get("nodes", {}),
        "teams": read(os.path.join(root, "inventory", "teams.toml")).get("teams", {}),
        "profiles": read(os.path.join(root, "inventory", "profiles.toml")).get("profiles", {}),
        "models": {},
    }
    model_dir = os.path.join(root, "registry", "models")
    for name in sorted(os.listdir(model_dir)):
        if name.endswith(".toml"):
            inv["models"][name[: -len(".toml")]] = read(os.path.join(model_dir, name))
    return inv


def validate(inv: Dict) -> Tuple[List[str], List[str]]:
    errors: List[str] = []
    warnings: List[str] = []
    nodes = inv.get("nodes", {})
    models = inv.get("models", {})

    # --- nodes: budgets must fit the hardware
    for node_name, node in nodes.items():
        mem = node.get("memory_budget_gb", {})
        if sum(mem.values()) > node.get("memory_gb", 0):
            errors.append(f"node {node_name}: memory budget {sum(mem.values())} GB "
                          f"exceeds {node.get('memory_gb')} GB")
        disk = node.get("disk_budget_gb", {})
        if sum(disk.values()) > node.get("disk_available_gb", 0):
            errors.append(f"node {node_name}: disk budget {sum(disk.values())} GB "
                          f"exceeds {node.get('disk_available_gb')} GB available")

    # --- models: shape and pinning
    alias_owner: Dict[str, str] = {}
    for model_name, m in models.items():
        where = f"model {model_name}"
        missing = [k for k in MODEL_REQUIRED if k not in m]
        if missing:
            errors.append(f"{where}: missing fields {missing}")
            continue
        if m["status"] not in ALLOWED_STATUS:
            errors.append(f"{where}: status must be one of {sorted(ALLOWED_STATUS)}")
        if m["format"] not in ALLOWED_FORMATS:
            errors.append(f"{where}: format '{m['format']}' not allowed "
                          f"(allowed: {sorted(ALLOWED_FORMATS)})")
        if m["engine"] not in ALLOWED_ENGINES:
            errors.append(f"{where}: unknown engine '{m['engine']}'")
        if m["node"] not in nodes:
            errors.append(f"{where}: unknown node '{m['node']}'")
        for k in ("weights_gb", "kv_budget_gb"):
            if k not in m["memory"]:
                errors.append(f"{where}: memory.{k} missing")

        if m["status"] == "draft":
            warnings.append(f"{where}: draft (not deployed)")
            continue
        if m["status"] == "retired":
            continue

        # active models must be fully pinned
        if not REVISION_RE.match(str(m["revision"])):
            errors.append(f"{where}: revision must be a commit hash, got '{m['revision']}'")
        for k in ("source", "engine_model_id"):
            if "CHANGEME" in str(m[k]):
                errors.append(f"{where}: {k} is a placeholder")
        if not m.get("license"):
            errors.append(f"{where}: license missing (record it; non-Apache/MIT licences need sign-off)")
        if m["format"] == "gguf":
            if not m.get("include"):
                errors.append(f"{where}: gguf models must list their files in `include` (repos hold several quantizations)")
            if not m.get("model_file"):
                errors.append(f"{where}: gguf models need `model_file` (the file the engine loads)")
            for k in ("model_file", "draft_file"):
                f = m.get(k)
                if f and not any(fnmatch.fnmatchcase(f, p) for p in m.get("include", [])):
                    errors.append(f"{where}: {k} '{f}' is not covered by `include`")
        for alias in m["aliases"]:
            if alias in alias_owner:
                errors.append(f"{where}: alias '{alias}' already used by {alias_owner[alias]}")
            alias_owner[alias] = model_name

    # --- per-node capacity of active models
    for node_name, node in nodes.items():
        active = {n: m for n, m in models.items()
                  if m.get("status") == "active" and m.get("node") == node_name}
        mem_used = sum(m["memory"]["weights_gb"] + m["memory"]["kv_budget_gb"]
                       for m in active.values())
        mem_cap = node.get("memory_budget_gb", {}).get("models", 0)
        if mem_used > mem_cap:
            errors.append(f"node {node_name}: active models need {mem_used} GB memory, "
                          f"budget is {mem_cap} GB")
        disk_used = sum(m["disk_gb"] for m in active.values())
        disk_cap = node.get("disk_budget_gb", {}).get("models", 0)
        if disk_used > disk_cap:
            errors.append(f"node {node_name}: active models need {disk_used} GB disk, "
                          f"budget is {disk_cap} GB")
        experimental = [n for n, m in active.items()
                        if any(a.startswith(EXPERIMENTAL_PREFIX) for a in m["aliases"])]
        if len(experimental) > node.get("max_experimental_models", 0):
            errors.append(f"node {node_name}: {len(experimental)} experimental models active, "
                          f"max {node.get('max_experimental_models', 0)}")

    # --- teams and profiles
    profiles = inv.get("profiles", {})
    for team_name, team in inv.get("teams", {}).items():
        if team.get("profile") not in profiles:
            errors.append(f"team {team_name}: unknown profile '{team.get('profile')}'")
        if not team.get("members"):
            warnings.append(f"team {team_name}: no members")
    for profile_name, p in profiles.items():
        if not p.get("allowed_aliases"):
            errors.append(f"profile {profile_name}: allowed_aliases is empty")

    return errors, warnings


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", default=os.path.join(os.path.dirname(__file__), ".."))
    ap.add_argument("--dump-json", action="store_true", help="print the inventory as JSON")
    args = ap.parse_args(argv)

    inv = load_inventory(args.root)
    if args.dump_json:
        print(json.dumps(inv, indent=2))
        return 0
    errors, warnings = validate(inv)
    for w in warnings:
        print(f"warning: {w}")
    for e in errors:
        print(f"error: {e}")
    print(f"{len(errors)} error(s), {len(warnings)} warning(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
