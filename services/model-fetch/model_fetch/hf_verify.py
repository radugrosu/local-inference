#!/usr/bin/env python3
"""Verify a downloaded model directory against a pinned Hugging Face revision.

Checks that every file of a download matches the revision recorded in registry/models/<name>.toml:
  - LFS files (weights): size + sha256 from the HF API
  - small files (config, tokenizer): git blob sha1 from the HF API
With `include` (glob patterns, as in the registry), only matching files are checked and all of them
must exist; without it, every repo file must exist except README/.gitattributes-type files. `full=False` checks presence and sizes only (seconds instead of minutes). Stdlib only.

  python3 -m model_fetch.hf_verify <model-dir> <owner/repo> <revision>   # exit 1 on mismatch
"""
import fnmatch
import hashlib
import json
import os
import sys
import urllib.request

OPTIONAL = {".gitattributes", "README.md", "LICENSE", "LICENSE.md", "NOTICE"}


def hf_files(repo: str, revision: str):
    url = f"https://huggingface.co/api/models/{repo}/revision/{revision}?blobs=true"
    with urllib.request.urlopen(url, timeout=60) as r:
        meta = json.load(r)
    if meta.get("sha") != revision:
        raise ValueError(f"HF resolved {revision} to {meta.get('sha')}; pin the full commit sha")
    return meta["siblings"]


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def git_blob_sha1(path: str) -> str:
    with open(path, "rb") as f:
        data = f.read()
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def select(siblings, include=None):
    if not include:
        return list(siblings)
    return [s for s in siblings if any(fnmatch.fnmatchcase(s["rfilename"], p) for p in include)]


def verify(model_dir: str, siblings, full: bool = True, include=None) -> list:
    errors = []
    selected = select(siblings, include)
    if include and not selected:
        return [f"no repo file matches include {include}"]
    for s in selected:
        name = s["rfilename"]
        path = os.path.join(model_dir, name)
        if not os.path.exists(path):
            if include or os.path.basename(name) not in OPTIONAL:
                errors.append(f"missing: {name}")
            continue
        lfs = s.get("lfs")
        if lfs:
            size = os.path.getsize(path)
            if size != lfs["size"]:
                errors.append(f"size mismatch: {name} ({size} != {lfs['size']})")
                continue
            if not full:
                continue
            print(f"  hashing {name} ({size / 1e9:.1f} GB)", flush=True)
            if sha256_file(path) != lfs["sha256"]:
                errors.append(f"sha256 mismatch: {name}")
        elif full and s.get("blobId") and git_blob_sha1(path) != s["blobId"]:
            errors.append(f"blob mismatch: {name}")
    return errors


def verify_dir(model_dir: str, repo: str, revision: str, full: bool = True, include=None) -> list:
    return verify(model_dir, hf_files(repo, revision), full, include)


def main(argv):
    if len(argv) != 4:
        print(__doc__.strip().splitlines()[-1].strip())
        return 2
    model_dir, repo, revision = argv[1:]
    try:
        errors = verify_dir(model_dir, repo, revision)
    except ValueError as e:
        print(f"error: {e}")
        return 1
    for e in errors:
        print(f"error: {e}")
    print("OK: matches" if not errors else f"FAILED: {len(errors)} problem(s)", repo, revision)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
