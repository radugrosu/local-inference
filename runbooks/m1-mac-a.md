# M1: first bring-up of Mac A

Mac A runs the platform from this repo. One command does everything; it is safe to re-run.

```bash
cd ~/work/local_inference && git pull
provisioning/nix/provision.sh
```

Root is needed only for two short steps: the Nix install (skipped when Nix is present) and
activating the built configuration. Admin comes from the Privileges app, and only you can grant it.
You don't need it when you start: the long parts (build, 168 GB download, verification) run as you.
Before a root step, if you're admin, the script extends it (`PrivilegesCLI --add`) and asks for your
sudo password. If you're not, it beeps, asks you to get admin in Privileges, and continues as soon
as you have it. With `--yes` it stops instead, and a re-run resumes. Be at the machine when the
build finishes. It also asks once before turning the machine into node `mac-a`. In order:
1. **preflight**: the repo is clean and at `origin/main`; baseline MDM probe
2. **nix**: installs Determinate Nix if missing, then runs the Nix-under-MDM functional test
3. **stack checks**: `tools/check.sh`
4. **deploy**: builds the configuration as you (first time compiles llama.cpp and Grafana: slow),
   then `sudo darwin-rebuild switch` activates it (nix-darwin moves `/etc/zshrc` etc. aside as
   `*.before-nix-darwin`, which is expected)
5. **verify**: waits for each active model to download (168 GB for Flash-Next), verify and serve,
   then runs the node contract, the no-prompt-at-rest canary (SPEC §6) and a memory snapshot.
   The canary scans the files you can read. For every file: `sudo -v && provisioning/nix/provision.sh verify`.
   Ctrl-C during the wait is safe; resume with `provisioning/nix/provision.sh verify`
6. **after-state**: MDM probe again, and Jamf events seen during the run

Results go to `test-results/mac-a-<timestamp>/` (git-ignored: device identifiers). Bring the folder
back to the laptop.

Options: `--dry-run` (shows what would happen and stops before deploy), `--yes` (no prompt),
`--allow-dirty`, `--node <name>`.

Which model is served comes from the registry: `qwen3.8-flash-next-q6k` (alias `coder`) is
`active`. Only one candidate fits at a time, and the build refuses a config over the memory budget.
To switch to Qwen4: set Flash-Next to `draft` and Qwen4 to `active`, commit and push, then re-run
the command on Mac A.

## Tailnet (once)
Mac A appears on the tailnet as `gw` (inventory `tailscale_hostname`), tagged `tag:ai-node`.
1. Admin console (a member of `group:ai-platform-admins`): paste `network/tailscale-policy.hujson`
   into Access controls with real logins in both groups; DNS: MagicDNS and HTTPS certificates on;
   Settings > Keys: generate a single-use, pre-approved auth key with tag `tag:ai-node`.
2. Add the same pilot logins to `inventory/teams.toml` (the policy service allows only members),
   commit and push.
3. On Mac A: `provisioning/nix/provision.sh`. It asks for the key before building (input hidden,
   Enter skips), joins after activation (`--hostname=gw --advertise-tags=tag:ai-node
   --accept-dns=false`: Mac A keeps its own DNS), then starts `tailscale serve` (443 → gateway,
   8443 → Grafana). `verify` writes the tailnet name and serve config to `tailnet.txt`.
4. From a pilot laptop on the tailnet:
   `curl -s https://gw.<tailnet>.ts.net/v1/models` lists `coder`; a chat request answers;
   `curl -s https://gw.<tailnet>.ts.net/model/info` is refused (401: admin routes need the master key);
   `https://gw.<tailnet>.ts.net:8443` opens Grafana as that user (Viewer).
   Also check the laptop next to Akamai ETP / Zscaler, on and off MaerskNet (SPEC §14 #12).

## When something fails
- Model download or verification: `/var/log/aiplatform/model-fetch.log`; retry with
  `sudo launchctl kickstart -k system/org.nixos.model-fetch`
- Engine: `/var/log/aiplatform/engine-<model>.log`

## Undo
- Previous configuration: `sudo darwin-rebuild switch --rollback`
- nix-darwin entirely: `sudo nix run --inputs-from ./provisioning/nix nix-darwin#darwin-uninstaller`
- Model weights: `sudo rm -rf /var/lib/aiplatform/models/<model>`
- Nix: `/nix/nix-installer uninstall` (elevated)
