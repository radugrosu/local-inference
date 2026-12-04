# Test-only: minimal nix-darwin config for checking nix-darwin coexistence with Maersk MDM on a
# managed laptop (SPEC §14 #12). Step 1 touches nothing MDM also manages. Overlapping settings are
# added later, one at a time, under `overlapSteps`.
#
# Activate (elevated privileges, from the repo root):
#   sudo TEST_USER=$(id -un) /nix/var/nix/profiles/default/bin/nix run --inputs-from ./provisioning/nix \
#     nix-darwin#darwin-rebuild -- switch --impure --flake ./provisioning/nix#test-laptop
# Remove:  sudo nix run --inputs-from ./provisioning/nix nix-darwin#darwin-uninstaller
{ pkgs, lib, testUser, ... }:
{
  nixpkgs.hostPlatform = "aarch64-darwin";
  system.stateVersion = 6;
  system.primaryUser = testUser;

  nix.enable = false; # Determinate manages Nix

  # A harmless, visible change: one package in the system profile and one launchd daemon.
  environment.systemPackages = [ pkgs.hello ];
  launchd.daemons.mdm-coexistence-probe.serviceConfig = {
    ProgramArguments = [ "/bin/sh" "-c" "date > /tmp/mdm-coexistence-probe.last-run" ];
    StartInterval = 3600;
    RunAtLoad = true;
  };

  # Overlap steps (enable one at a time, re-run tools/mdm-probe.sh after each):
  # power.sleep.computer = "never";          # MDM energy settings?
  # power.restartAfterPowerFailure = true;
  # system.defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;  # vs Nudge/MDM
}
