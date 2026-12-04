#!/usr/bin/env python3
"""Verify a downloaded model directory against a pinned Hugging Face revision.

LM Studio's `lms get` cannot pin a revision, so after a download we check that every weight file
matches the revision recorded in registry/models/<name>.toml:
  - LFS files (weights): size + sha256 from the HF API
  - small files (config, tokenizer): git blob sha1 from the HF API
Files the HF repo lists but the directory lacks are reported; only README/.gitattributes-type files
may be missing. Stdlib only. Exit 1 on any mismatch.

  python3 tools/verify_hf_model.py <model-dir> <owner/repo> <revision>
"""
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
        raise SystemExit(f"HF resolved {revision} to {meta.get('sha')}; pin the full commit sha")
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


def verify(model_dir: str, siblings) -> list:
    errors = []
    for s in siblings:
        name = s["rfilename"]
        path = os.path.join(model_dir, name)
        if not os.path.exists(path):
            if os.path.basename(name) not in OPTIONAL:
                errors.append(f"missing: {name}")
            continue
        lfs = s.get("lfs")
        if lfs:
            size = os.path.getsize(path)
            if size != lfs["size"]:
                errors.append(f"size mismatch: {name} ({size} != {lfs['size']})")
                continue
            print(f"  hashing {name} ({size / 1e9:.1f} GB)", flush=True)
            if sha256_file(path) != lfs["sha256"]:
                errors.append(f"sha256 mismatch: {name}")
        elif s.get("blobId") and git_blob_sha1(path) != s["blobId"]:
            errors.append(f"blob mismatch: {name}")
    return errors


def main(argv):
    if len(argv) != 4:
        print(__doc__.strip().splitlines()[-1].strip())
        return 2
    model_dir, repo, revision = argv[1:]
    errors = verify(model_dir, hf_files(repo, revision))
    for e in errors:
        print(f"error: {e}")
    print("OK: matches" if not errors else f"FAILED: {len(errors)} problem(s)", repo, revision)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
