#!/usr/bin/env bash
# Read-only probe of a managed Mac, to test Nix / nix-darwin coexistence with MDM.
# Changes nothing. Run before and after each test step and diff the outputs:
#   tools/mdm-probe.sh > probe-before.txt   ...   tools/mdm-probe.sh > probe-after.txt
#   diff probe-before.txt probe-after.txt
# Some sections show more detail with sudo; the script never asks for it.
set -u

section() { printf '\n=== %s ===\n' "$1"; }
run() { printf '$ %s\n' "$*"; "$@" 2>&1 || printf '(exit %s)\n' "$?"; }

section "host"
run sw_vers
run uname -m
printf 'user=%s admin=%s\n' "$(id -un)" "$(id -Gn | tr ' ' '\n' | grep -qx admin && echo yes || echo no)"

section "disk encryption / system integrity"
run fdesetup status
run csrutil status
run spctl --status

section "MDM enrollment and configuration profiles"
run profiles status -type enrollment
# Payload types and names only (no values), stable enough to diff.
system_profiler SPConfigurationProfileDataType 2>/dev/null \
  | grep -E '^\s+(Description|Display Name|Identifier|Organization|Type):' | sed 's/^ *//' | sort -u

section "system extensions"
run systemextensionsctl list

section "management / security agents (process names)"
for p in jamf IntuneMdmAgent Kandji falcon wdavdaemon "Microsoft Defender" SentinelAgent santad Zscaler \
         GlobalProtect "Cisco Secure Client" netskope tailscaled; do
  if pgrep -qif "$p"; then echo "running: $p"; fi
done

section "binary authorization (Santa)"
if command -v santactl >/dev/null; then run santactl status; else echo "santactl not found"; fi

section "network: proxy and TLS inspection"
run scutil --proxy
for url in https://cache.nixos.org/nix-cache-info https://github.com https://install.determinate.systems; do
  issuer=$(curl -sv --max-time 10 -o /dev/null "$url" 2>&1 | grep -i '^\* *issuer:' | head -1 | sed 's/^\* *//')
  echo "$url -> ${issuer:-no TLS info (blocked or unreachable?)}"
done

section "jamf activity (restrictions / kills / policies touching our tools)"
if [ -r /var/log/jamf.log ]; then
  grep -iE 'restricted|blocked|kill|nix|tailscale|lmstudio|lm studio' /var/log/jamf.log | tail -n 20 \
    || echo "no matching jamf events"
else
  echo "/var/log/jamf.log not readable"
fi

section "nix footprint"
command -v nix >/dev/null && run nix --version || echo "nix not on PATH"
[ -e /etc/synthetic.conf ] && echo "/etc/synthetic.conf present" || echo "/etc/synthetic.conf absent"
diskutil apfs list 2>/dev/null | grep -iE 'Name: +Nix' || echo "no Nix APFS volume"
ls /Library/LaunchDaemons 2>/dev/null | grep -iE 'nix|darwin' || echo "no nix launch daemons"
dscl . -list /Users 2>/dev/null | grep -c -i nixbld | sed 's/^/nixbld users: /'
[ -d /run/current-system ] && echo "nix-darwin: /run/current-system present" || echo "nix-darwin: not active"
