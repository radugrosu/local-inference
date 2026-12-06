#!/usr/bin/env bash
# Provision an inference node from this repo, end to end. Idempotent: re-run any time.
#
#   provisioning/nix/provision.sh [--node mac-a] [--yes] [--allow-dirty] [--dry-run]   # everything
#   provisioning/nix/provision.sh verify [--node mac-a]                                # checks only
#
# Steps: preflight (repo clean and up to date, baseline probe) -> install Nix if missing (+ MDM
# functional test) -> stack checks -> deploy (nix-darwin switch) -> wait for models to download,
# verify and serve -> node contract, no-prompt-at-rest canary, memory -> after-state probe.
# Root is needed only for two short steps: Nix install and activation. Admin comes from the Privileges
# app, which only you can grant, and it is time-limited. The script extends it if you have it and
# waits for you if you don't. The long steps (build, download, verification) run as you.
# Results: test-results/<node>-<timestamp>/ (git-ignored: contains device identifiers).
set -euo pipefail

NODE=mac-a; YES=0; DIRTY=0; DRY=0; MODE=all
while [ $# -gt 0 ]; do
  case "$1" in
    verify) MODE=verify ;;
    --node) NODE="$2"; shift ;;
    --yes) YES=1 ;;
    --allow-dirty) DIRTY=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

REPO="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$REPO"
FLAKE="$REPO/provisioning/nix"
NIX=/nix/var/nix/profiles/default/bin/nix
OUT="$REPO/test-results/$NODE-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
JAMF_LOG=/var/log/jamf.log
JAMF0=$( [ -r $JAMF_LOG ] && wc -l < $JAMF_LOG || echo 0 )

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { printf '   + %s\n' "$*"; [ "$DRY" = 1 ] || "$@"; }
py()   { "$PY" "$@"; }

# ------------------------------------------------------------------ preflight
step "preflight ($NODE, results in ${OUT#$REPO/})"
[ "$(uname -sm)" = "Darwin arm64" ] || die "needs macOS on Apple Silicon"
[ "$(id -u)" != 0 ] || die "run as yourself, not root; the script asks for elevated privileges itself"

# Admin: only you can grant it (Privileges app); PrivilegesCLI --add merely extends it once granted.
is_admin() { id -Gn | tr ' ' '\n' | grep -qx admin; }
admin_status() { PrivilegesCLI --status 2>&1 | tail -n 1 || true; }
elevate() {  # $1 = what it is for
  if ! is_admin; then
    printf '\a'
    [ "$YES" = 0 ] && [ -t 0 ] || die "$1 needs administrator privileges; get them in Privileges and re-run (resumes where it was)"
    info ">>> $1 needs administrator privileges: get them in Privileges now (continues automatically;"
    info "    Ctrl-C to stop, re-running later resumes where it was)"
    until is_admin; do sleep 5; done
  fi
  PrivilegesCLI --add >/dev/null 2>&1 || true   # extend, so the window can't close mid-step
  info "admin: $(admin_status)"
  printf '\a'
  sudo -v || die "sudo refused; re-run once you have administrator privileges"
}
unelevate() { sudo -k; }
TS_KEY_FILE=""
trap 'unelevate; [ -z "$TS_KEY_FILE" ] || rm -f "$TS_KEY_FILE"' EXIT
if [ "$DRY" = 0 ] && command -v PrivilegesCLI >/dev/null; then
  is_admin && info "admin: $(admin_status)" || info "not admin now: fine, the build runs without it; you'll be asked when root is needed"
fi
if [ "$MODE" = all ]; then
  if [ -n "$(git status --porcelain)" ] && [ "$DIRTY" = 0 ]; then
    die "uncommitted changes; commit them or pass --allow-dirty (a node is deployed from main)"
  fi
  if git fetch -q origin 2>/dev/null && git rev-parse -q --verify origin/main >/dev/null; then
    if ! git merge-base --is-ancestor origin/main HEAD; then
      run git pull --ff-only -q || die "cannot fast-forward to origin/main"
    fi
  else
    info "cannot reach origin; deploying the local checkout"
  fi
  info "deploying commit $(git rev-parse --short HEAD): $(git log -1 --format=%s)"
fi
git rev-parse HEAD > "$OUT/commit.txt"
tools/mdm-probe.sh > "$OUT/probe-before.txt" 2>&1 || true

# ------------------------------------------------------------------ nix
if [ "$MODE" = all ]; then
  step "nix"
  FRESH=0
  if [ -x "$NIX" ]; then
    info "present: $("$NIX" --version)"
  else
    info "not installed: installing Determinate Nix (needs elevated privileges)"
    if [ "$DRY" = 0 ]; then
      elevate "Nix install"
      curl -fsSL https://install.determinate.systems/nix | sh -s -- install --no-confirm 2>&1 | tee "$OUT/nix-install.log"
      unelevate
    fi
    FRESH=1
  fi
  if [ "$FRESH" = 1 ] && [ "$DRY" = 0 ]; then
    info "first install: running the Nix-under-MDM functional test"
    PATH="/nix/var/nix/profiles/default/bin:$PATH" provisioning/nix/tests/nix-mdm-test.sh 2>&1 \
      | tee "$OUT/nix-mdm-test.txt" | grep -E '^(PASS|FAIL)' | sed 's/^/   /' || true
  fi
fi
[ "$DRY" = 1 ] && [ ! -x "$NIX" ] && { info "(dry run, no Nix: stopping here)"; exit 0; }
PY="$("$NIX" build --no-link --print-out-paths --inputs-from "$FLAKE" nixpkgs#python3 2>/dev/null)/bin/python3"
tsopt() { "$NIX" eval --raw "$FLAKE#darwinConfigurations.$NODE.config.platform.tailscale.$1" 2>/dev/null || true; }
TS=$(tsopt cli); TS_HOST=$(tsopt hostname); TS_TAG=$(tsopt tag)
ts_joined() { [ -x "$TS" ] && "$TS" status >/dev/null 2>&1; }

# ------------------------------------------------------------------ checks + deploy
if [ "$MODE" = all ]; then
  step "stack checks"
  PYTHON="$PY" tools/check.sh > "$OUT/check.txt" 2>&1 || { cat "$OUT/check.txt"; die "tools/check.sh failed"; }
  info "$(grep -E 'error\(s\)' "$OUT/check.txt")"

  step "deploy"
  models=$("$NIX" eval --json "$FLAKE#darwinConfigurations.$NODE.config.platform.engine.endpoints" 2>/dev/null \
    | py -c 'import json,sys; print(", ".join(f"{v["aliases"]} -> {k} :{v["port"]}" for k,v in json.load(sys.stdin).items()) or "none")')
  info "machine: $(scutil --get ComputerName 2>/dev/null || hostname)   becomes node: $NODE"
  info "models: $models"
  if [ "$YES" = 0 ] && [ "$DRY" = 0 ]; then
    read -r -p "   Deploy $NODE onto this machine? [y/N] " ans; [ "$ans" = y ] || die "aborted"
  fi
  # Tailnet: joined once, with a single-use auth key tagged for the node. Asked for now, not in the
  # middle of the elevated step. The key goes to a 0600 temp file (never on a command line) and is
  # deleted right after use or on exit.
  if [ -n "$TS" ] && ! ts_joined; then
    if [ "$YES" = 0 ] && [ "$DRY" = 0 ] && [ -t 0 ]; then
      info "not on the tailnet yet: paste a single-use, pre-approved auth key tagged $TS_TAG"
      info "(Tailscale admin console > Settings > Keys), or press Enter to skip joining for now"
      read -r -s -p "   Tailscale auth key: " key; echo
      if [ -n "$key" ]; then
        TS_KEY_FILE=$(mktemp); chmod 600 "$TS_KEY_FILE"; printf '%s' "$key" > "$TS_KEY_FILE"
      fi
      unset key
    else
      info "not on the tailnet; run without --yes to join"
    fi
  fi
  # Build as yourself (the Nix daemon does the work; no root, however long it takes), then activate
  # the finished build with root, which is short.
  info "+ nix build darwinConfigurations.$NODE.system   (no privileges; first build compiles llama.cpp: slow)"
  if [ "$DRY" = 0 ]; then
    "$NIX" build --no-link --print-out-paths "$FLAKE#darwinConfigurations.$NODE.system" 2>&1 \
      | tee "$OUT/build.log" || die "build failed, see ${OUT#$REPO/}/build.log"
    DR="$("$NIX" build --no-link --print-out-paths --inputs-from "$FLAKE" nix-darwin#darwin-rebuild)/bin/darwin-rebuild"
  fi
  info "+ sudo darwin-rebuild switch --flake provisioning/nix#$NODE   (activation only: short)"
  if [ "$DRY" = 0 ]; then
    elevate "activating the $NODE configuration"
    sudo "$DR" switch --flake "$FLAKE#$NODE" 2>&1 | tee "$OUT/deploy.log" \
      || die "activation failed, see ${OUT#$REPO/}/deploy.log"
    # nix-darwin reloads a job only when its plist changed, so a one-shot model-fetch that failed
    # (or was interrupted) would stay failed. Reload it unless it is running: RunAtLoad runs it,
    # and it skips verified models. Not `kickstart`: on a job stuck in "spawn failed" it blocks.
    mf=system/org.nixos.model-fetch
    if ! launchctl print "$mf" 2>/dev/null | grep -q 'state = running'; then
      sudo launchctl bootout "$mf" 2>/dev/null || true
      sudo launchctl bootstrap system /Library/LaunchDaemons/org.nixos.model-fetch.plist \
        || info "could not start model-fetch"
    fi
    if [ -n "$TS_KEY_FILE" ]; then
      info "+ joining the tailnet as $TS_HOST ($TS_TAG)"
      sudo "$TS" up --auth-key="file:$TS_KEY_FILE" --hostname="$TS_HOST" --advertise-tags="$TS_TAG" \
        --accept-dns=false || info "tailscale up failed; re-run to retry with a new key"
      rm -f "$TS_KEY_FILE"; TS_KEY_FILE=""
    fi
    # The one-shot `tailscale serve` jobs fail while the node is logged out; once it is in, re-run
    # those that have not succeeded (serve --bg persists its config in tailscaled).
    if ts_joined; then
      for j in tailscale-serve-gateway tailscale-serve-grafana; do
        if ! launchctl print "system/org.nixos.$j" 2>/dev/null | grep -q 'last exit code = 0'; then
          sudo launchctl bootout "system/org.nixos.$j" 2>/dev/null || true
          sudo launchctl bootstrap system "/Library/LaunchDaemons/org.nixos.$j.plist" \
            || info "could not start $j"
        fi
      done
    fi
    unelevate
  fi
fi
[ "$DRY" = 1 ] && { info "(dry run: stopping before verification)"; exit 0; }

# ------------------------------------------------------------------ verify
step "verify"
launchctl print system 2>/dev/null | grep org.nixos > "$OUT/launchd.txt" || true
info "$(wc -l < "$OUT/launchd.txt" | tr -d ' ') platform jobs loaded"
if ts_joined; then
  "$TS" status --json 2>/dev/null | py -c 'import json,sys; s=json.load(sys.stdin)["Self"]; print(s.get("DNSName","").rstrip("."), ",".join(s.get("Tags") or []))' \
    > "$OUT/tailnet.txt" 2>&1 || true
  "$TS" serve status >> "$OUT/tailnet.txt" 2>&1 || true
  info "tailnet: $(head -1 "$OUT/tailnet.txt")   (serve config in tailnet.txt)"
else
  info "tailnet: not joined"
fi
ENDPOINTS=$("$NIX" eval --json "$FLAKE#darwinConfigurations.$NODE.config.platform.engine.endpoints" 2>/dev/null)
EPS=$(echo "$ENDPOINTS" | py -c 'import json,sys; [print(k, v["port"], v["id"]) for k,v in json.load(sys.stdin).items()]')
[ -n "$EPS" ] || info "no active models on $NODE"

# macOS ships bash 3.2 (no mapfile); read from fd 3 so commands inside the loop keep stdin.
while read -r name port id <&3; do
  [ -n "$name" ] || continue
  info "$name: waiting for download + verification + load (Ctrl-C is safe; re-run: provision.sh verify)"
  last=""
  until curl -sf "http://127.0.0.1:$port/health" >/dev/null 2>&1; do
    # Progress is best effort: the log may not exist yet and the state dir is not readable by you;
    # under set -e + pipefail an unguarded failure here would end the script silently.
    line=$(tail -n 1 /var/log/aiplatform/model-fetch.log 2>/dev/null | cut -c1-120 || true)
    size=$(du -sh "/var/lib/aiplatform/models/$name" 2>/dev/null | cut -f1 || true)
    [ -n "$size" ] || size=$(sudo -n du -sh "/var/lib/aiplatform/models/$name" 2>/dev/null | cut -f1 || true)
    [ "$line $size" != "$last" ] && info "  [$(date +%H:%M)] ${size:-0} on disk | ${line:-model-fetch not started}"
    last="$line $size"
    grep -q "$name: FAILED" /var/log/aiplatform/model-fetch.log 2>/dev/null && die "model-fetch failed for $name (see /var/log/aiplatform/model-fetch.log)"
    sleep 30
  done
  info "$name: serving on :$port"

  NODE_BASE_URL="http://127.0.0.1:$port/v1" NODE_MODEL="$id" \
    py -m unittest contracts/node/test_node_contract.py -v > "$OUT/node-contract-$name.txt" 2>&1 \
    && info "$name: node contract PASS" || info "$name: node contract FAIL (see node-contract-$name.txt)"

  C="CANARY-$(uuidgen)"
  curl -s "http://127.0.0.1:$port/v1/chat/completions" -H 'Content-Type: application/json' \
    -d "{\"model\":\"$id\",\"max_tokens\":5,\"messages\":[{\"role\":\"user\",\"content\":\"Repeat: $C\"}]}" >/dev/null
  sleep 3
  # Unprivileged by default: covers what you can read (the logs are world-readable). If sudo works
  # without a password (you ran `sudo -v` before `provision.sh verify`), it covers every file.
  if sudo -n true 2>/dev/null; then
    res=$(sudo -n grep -rl --exclude-dir=models "$C" /var/log/aiplatform /var/lib/aiplatform 2>&1 || true); scope="all files"
  else
    res=$(grep -rl --exclude-dir=models "$C" /var/log/aiplatform /var/lib/aiplatform 2>&1 || true)
    scope="readable files; $(echo "$res" | grep -c 'Permission denied' || true) unreadable, full scan: sudo -v && provision.sh verify"
  fi
  hits=$(echo "$res" | grep -v '^grep: ' || true)
  echo "$res" > "$OUT/canary-$name.txt"
  [ -z "$hits" ] && info "$name: no prompt content at rest PASS ($scope)" || info "$name: prompt content found in: $hits FAIL"
done 3<<<"$EPS"

{ memory_pressure | tail -1; sysctl iogpu.wired_limit_mb; ps -axo rss,comm | sort -rn | head -5; } > "$OUT/memory.txt" 2>&1 || true
info "$(head -1 "$OUT/memory.txt")"

# ------------------------------------------------------------------ after
step "after-state"
tools/mdm-probe.sh > "$OUT/probe-after.txt" 2>&1 || true
if [ -r $JAMF_LOG ]; then
  tail -n +"$((JAMF0 + 1))" $JAMF_LOG | grep -iE 'restricted|blocked|kill|nix|llama' > "$OUT/jamf-during.txt" || true
  info "jamf events during this run: $(wc -l < "$OUT/jamf-during.txt" | tr -d ' ')"
fi
info "done; results in ${OUT#$REPO/}"
