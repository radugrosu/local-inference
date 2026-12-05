# M1: first bring-up of Mac A

Goal: Mac A runs the platform from this repo. The only manual install is Nix; everything else
(llama.cpp, model download + verification, gateway, policy service, telemetry, Tailscale daemon)
comes from `provisioning/nix`. Results go to `test-results/` (git-ignored: device identifiers).

## 0. Get the current repo onto Mac A
On the laptop, after committing: `git -C ~/work/local_inference bundle create ~/local_inference.bundle --all`,
copy it to Mac A, then on Mac A:
```bash
cd ~/work/local_inference && git pull ~/Downloads/local_inference.bundle main
mkdir -p test-results
```

## 1. Baseline (no privileges)
```bash
tools/mdm-probe.sh > test-results/mac-a-probe-before.txt 2>&1
{ sw_vers; system_profiler SPHardwareDataType | grep -E 'Chip|Memory|Model Name'; df -h /; } \
  > test-results/mac-a-hardware.txt 2>&1
ls -d /nix ~/.lmstudio 2>&1 | tee test-results/mac-a-preexisting.txt   # expect: neither exists
JAMF0=$(wc -l < /var/log/jamf.log)
```

## 2. Install Nix (elevated privileges)
```bash
curl -fsSL https://install.determinate.systems/nix | sh -s -- install 2>&1 | tee test-results/mac-a-nix-install.log
```
New terminal, then:
```bash
cd ~/work/local_inference
provisioning/nix/tests/nix-mdm-test.sh 2>&1 | tee test-results/mac-a-nix-mdm-test.txt   # laptop: 10/10
```

## 3. Model
`qwen3.8-flash-next-q6k` (alias `coder`) is already `active` in the registry. One model at a time:
both candidates together exceed the memory budget, and the build refuses that. To switch to Qwen4
later, set Flash-Next to `draft` and Qwen4 to `active`, commit, deploy.

## 4. Deploy (elevated privileges)
First time (darwin-rebuild is not installed yet):
```bash
sudo /nix/var/nix/profiles/default/bin/nix run --inputs-from ./provisioning/nix \
  nix-darwin#darwin-rebuild -- switch --flake ./provisioning/nix#mac-a 2>&1 | tee test-results/mac-a-deploy-1.log
```
Afterwards: `sudo darwin-rebuild switch --flake ./provisioning/nix#mac-a`. The first build compiles
llama.cpp and Grafana from source (no cached darwin binaries): expect a while.
nix-darwin moves `/etc/zshrc` etc. aside as `*.before-nix-darwin` (seen on the laptop; expected).

## 5. Watch it come up
```bash
sudo launchctl list | grep org.nixos                   # all jobs loaded
tail -f /var/log/aiplatform/model-fetch.log            # 168 GB download, then "verifying", then "ok"
tail -f /var/log/aiplatform/engine-qwen3.8-flash-next-q6k.log   # starts once the stamp exists
```
The engine job waits (checks every 30 s) until the download is verified. A failed verification
leaves the model unserved; re-run with `sudo launchctl kickstart -k system/org.nixos.model-fetch`.

## 6. Verify
```bash
PY() { nix run --inputs-from ./provisioning/nix nixpkgs#python3 -- "$@"; }
NODE_BASE_URL=http://127.0.0.1:8100/v1 NODE_MODEL=qwen3.8-flash-next-q6k \
  PY -m unittest contracts/node/test_node_contract.py -v 2>&1 | tee test-results/mac-a-node-contract.txt
{ memory_pressure | tail -1; ps -axo rss,comm | sort -rn | head -5; sysctl iogpu.wired_limit_mb; } \
  > test-results/mac-a-memory.txt
```
No prompt content at rest (SPEC §6):
```bash
C="CANARY-$(uuidgen)"
curl -s http://127.0.0.1:8100/v1/chat/completions -H 'Content-Type: application/json' -d \
 "{\"model\":\"x\",\"max_tokens\":5,\"messages\":[{\"role\":\"user\",\"content\":\"Repeat: $C\"}]}" > /dev/null
sudo grep -rl "$C" /var/log/aiplatform /var/lib/aiplatform --exclude-dir=models \
  | tee test-results/mac-a-canary.txt                  # must be empty
```
Gateway (port 4000) needs a pilot team member in `inventory/teams.toml` and Tailscale; next step.

## 7. After-state
```bash
tools/mdm-probe.sh > test-results/mac-a-probe-after.txt 2>&1
tail -n +"$((JAMF0 + 1))" /var/log/jamf.log | grep -iE 'restricted|blocked|kill|nix|llama' \
  > test-results/mac-a-jamf-during.txt; wc -l < test-results/mac-a-jamf-during.txt
```
Bring `test-results/` back to the laptop.

## Undo
- Previous configuration: `sudo darwin-rebuild switch --rollback`.
- nix-darwin entirely: `sudo nix run --inputs-from ./provisioning/nix nix-darwin#darwin-uninstaller`.
- Model weights: `sudo rm -rf /var/lib/aiplatform/models/<model>`.
- Nix: `/nix/nix-installer uninstall` (elevated).
