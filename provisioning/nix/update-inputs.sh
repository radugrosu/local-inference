#!/usr/bin/env bash
# Update flake inputs without the GitHub REST API.
# `nix flake update` resolves github: branches via api.github.com, which allows 60 unauthenticated
# requests/hour per IP; the corporate egress IP is shared, so the limit is usually exhausted.
# This resolves each branch with `git ls-remote` (git protocol, not rate-limited) and locks the
# exact commit; fetching a pinned commit downloads a tarball and needs no API call either.
set -euo pipefail
cd "$(dirname "$0")"  # the flake lives here

# input name | repo | branch  (keep in sync with flake.nix)
INPUTS=(
  "nixpkgs|NixOS/nixpkgs|nixpkgs-unstable"
  "nix-darwin|nix-darwin/nix-darwin|master"
)

args=()
for entry in "${INPUTS[@]}"; do
  IFS='|' read -r name repo branch <<<"$entry"
  rev="$(git ls-remote "https://github.com/$repo" "refs/heads/$branch" | cut -f1)"
  [ -n "$rev" ] || { echo "could not resolve $repo $branch" >&2; exit 1; }
  echo "$name: $repo@$branch -> $rev"
  args+=(--override-input "$name" "github:$repo/$rev")
done

nix flake lock "${args[@]}"
