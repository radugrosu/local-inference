#!/usr/bin/env bash
# Functional test of Nix on a managed Mac (SPEC.md §14 #12). Run AFTER installing Nix.
# Observes, does not work around: if something is blocked, the test records it and moves on.
#   provisioning/nix/tests/nix-mdm-test.sh 2>&1 | tee nix-mdm-test-$(date +%Y%m%d-%H%M).txt
# Run it once on MaerskNet and once off it (TLS inspection differs).
set -u

pass=0; fail=0
jamf_lines_at_start=$( [ -r /var/log/jamf.log ] && wc -l < /var/log/jamf.log || echo 0 )

check() {  # check <name> <command...>
  local name="$1"; shift
  local t0=$SECONDS out rc
  out="$("$@" 2>&1)"; rc=$?
  local dt=$((SECONDS - t0))
  if [ $rc -eq 0 ]; then
    pass=$((pass + 1)); printf 'PASS  %-38s %4ss\n' "$name" "$dt"
  else
    fail=$((fail + 1)); printf 'FAIL  %-38s %4ss  exit=%s' "$name" "$dt" "$rc"
    [ $rc -eq 137 ] && printf '  (SIGKILL: likely killed by EDR or a Jamf restriction)'
    printf '\n'; printf '%s\n' "$out" | tail -n 8 | sed 's/^/      /'
  fi
}

echo "== environment"
sw_vers -productVersion
networksetup -listallhardwareports >/dev/null 2>&1 && echo "wifi: $(networksetup -getairportnetwork en0 2>/dev/null | sed 's/.*: //')"
for url in https://cache.nixos.org/nix-cache-info https://github.com; do
  echo "$url issuer: $(curl -sv --max-time 10 -o /dev/null "$url" 2>&1 | grep -i '^\* *issuer:' | head -1 | sed 's/^\* *issuer: *//')"
done

# Pinned nixpkgs, resolved via git (no GitHub API); all nixpkgs references below use it.
rev="$(git ls-remote https://github.com/NixOS/nixpkgs refs/heads/nixpkgs-unstable 2>/dev/null | cut -f1)"
NIXPKGS="github:NixOS/nixpkgs/${rev:-missing}"
echo "nixpkgs: $NIXPKGS"

echo "== nix basics"
check "nix on PATH"                    nix --version
check "daemon reachable"               nix store ping
check "/nix volume mounted"            sh -c 'mount | grep -q " /nix "'

echo "== downloads (binary cache, TLS)"
check "fetch from cache.nixos.org"     nix build --no-link "$NIXPKGS#hello"
check "run cached binary"              nix run "$NIXPKGS#hello"
# github: refs are resolved through api.github.com, which rate-limits unauthenticated callers per IP;
# corporate egress shares one IP, so resolve with git (no API) and fetch the pinned rev as a tarball.
check "resolve ref via git (no API)"   git ls-remote --exit-code https://github.com/NixOS/nixpkgs refs/heads/nixpkgs-unstable
check "fetch pinned flake from github" nix flake metadata "$NIXPKGS"
echo "info  api.github.com rate limit: $(curl -s https://api.github.com/rate_limit | grep -m1 -o '"remaining": *[0-9]*' || echo unknown)"

echo "== local builds (EDR load: many short-lived processes)"
# A unique dummy attribute forces a real source build (configure + compile + tests) without
# --rebuild, whose determinism check fails on darwin for reasons unrelated to MDM/EDR.
check "build hello from source"        nix build --no-link --impure --expr \
  "(builtins.getFlake \"$NIXPKGS\").legacyPackages.\${builtins.currentSystem}.hello.overrideAttrs { mdmTest = \"$(date +%s)\"; }"
check "build a C program in sandbox"   nix build --no-link --impure --expr \
  "with (builtins.getFlake \"$NIXPKGS\").legacyPackages.\${builtins.currentSystem}; runCommandCC \"t-$(date +%s)\" { } ''echo 'int main(){return 0;}' > t.c; cc t.c -o \$out''"

echo "== repo checks"
flake_dir="$(cd "$(dirname "$0")/.." && pwd)"
check "evaluate mac-a config (this repo)" nix eval --raw \
  "$flake_dir#darwinConfigurations.mac-a.config.system.build.toplevel.drvPath"

echo "== after-effects"
if [ -r /var/log/jamf.log ]; then
  echo "jamf events during this test:"
  tail -n +"$((jamf_lines_at_start + 1))" /var/log/jamf.log | grep -iE 'restricted|blocked|kill|nix' | tail -n 20 || echo "  none"
fi
echo "Also check by hand: any CrowdStrike/Jamf pop-ups? Corporate SSO still works? Same after reboot and after 24 h?"

echo "== result: $pass passed, $fail failed"
[ $fail -eq 0 ]
