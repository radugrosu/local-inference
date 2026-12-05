"""Download the active models of a node at their pinned revisions and verify them.

Engine-neutral: any engine that serves files from <models-dir>/<model-name>/ can use it. Idempotent;
run at boot and after every deploy:

  python3 -m model_fetch.fetch --inventory inventory.json --node mac-a \\
      --dir /var/lib/aiplatform/models --hf /path/to/hf

Per active model on the node: if <dir>/<name>/.verified-<revision> exists, nothing to do. Otherwise
`hf download <repo> --revision <sha> [--include <glob>]... --local-dir <dir>/<name>`, then a full
check of every included file (size + sha256 / git blob sha1) against the pinned revision. Only then
the stamp is written; engine jobs wait for the stamp before serving, so an unverified or partial
download is never served. Models on disk but no longer active are reported, not deleted.
Exit 1 if any model could not be fetched or verified.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from typing import Dict, List

from . import hf_verify


def log(msg: str) -> None:
    print(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} model-fetch: {msg}", flush=True)


def wanted(inventory: Dict, node: str) -> List[Dict]:
    out = []
    for name, m in sorted(inventory.get("models", {}).items()):
        if m.get("status") != "active" or m.get("node") != node:
            continue
        if not m["source"].startswith("hf:"):
            raise ValueError(f"{name}: only hf: sources are supported, got {m['source']!r}")
        out.append({"name": name, "repo": m["source"][len("hf:"):], "revision": m["revision"],
                    "include": list(m.get("include", []))})
    return out


def stamp_path(models_dir: str, name: str, revision: str) -> str:
    return os.path.join(models_dir, name, f".verified-{revision}")


def is_verified(models_dir: str, name: str, revision: str) -> bool:
    return os.path.exists(stamp_path(models_dir, name, revision))


def write_stamp(models_dir: str, name: str, revision: str) -> None:
    d = os.path.join(models_dir, name)
    for f in os.listdir(d):
        if f.startswith(".verified-"):
            os.remove(os.path.join(d, f))
    with open(stamp_path(models_dir, name, revision), "w") as f:
        f.write(time.strftime("%Y-%m-%dT%H:%M:%S") + "\n")


def stale(models_dir: str, active_names: List[str]) -> List[str]:
    if not os.path.isdir(models_dir):
        return []
    return sorted(d for d in os.listdir(models_dir)
                  if os.path.isdir(os.path.join(models_dir, d)) and d not in active_names)


def download_cmd(hf: str, m: Dict, target: str) -> List[str]:
    cmd = [hf, "download", m["repo"], "--revision", m["revision"], "--local-dir", target]
    for pattern in m["include"]:
        cmd += ["--include", pattern]
    return cmd


def fetch_one(hf: str, models_dir: str, m: Dict) -> None:
    target = os.path.join(models_dir, m["name"])
    os.makedirs(target, exist_ok=True)
    free_gb = shutil.disk_usage(models_dir).free / 1e9
    log(f"{m['name']}: downloading {m['repo']}@{m['revision'][:12]} {m['include'] or ''} "
        f"({free_gb:.0f} GB free)")
    subprocess.run(download_cmd(hf, m, target), check=True)
    log(f"{m['name']}: verifying against the pinned revision")
    errors = hf_verify.verify_dir(target, m["repo"], m["revision"], full=True, include=m["include"] or None)
    if errors:
        raise RuntimeError(f"verification failed: {errors[:5]}")
    write_stamp(models_dir, m["name"], m["revision"])


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--inventory", required=True)
    ap.add_argument("--node", required=True)
    ap.add_argument("--dir", required=True, help="models directory")
    ap.add_argument("--hf", default="hf", help="path to the Hugging Face CLI")
    args = ap.parse_args(argv)

    with open(args.inventory) as f:
        models = wanted(json.load(f), args.node)
    os.makedirs(args.dir, exist_ok=True)
    failed = []
    for m in models:
        if is_verified(args.dir, m["name"], m["revision"]):
            log(f"{m['name']}: verified at {m['revision'][:12]}, nothing to do")
            continue
        try:
            fetch_one(args.hf, args.dir, m)
            log(f"{m['name']}: ok")
        except Exception as e:  # keep going: other models should still become available
            log(f"{m['name']}: FAILED: {e}")
            failed.append(m["name"])
    for d in stale(args.dir, [m["name"] for m in models]):
        log(f"not in the registry for this node (not deleted): {os.path.join(args.dir, d)}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
