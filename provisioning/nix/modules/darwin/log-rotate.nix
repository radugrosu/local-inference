# Rotation of the platform logs (<logDir>/*.log), by size, without restarting anything.
#
# newsyslog (system.newsyslog) does not fit: launchd opens StandardOutPath itself and hands the
# descriptor to the job, so after newsyslog's rename the job keeps writing to the rotated file and
# only a restart would switch it (for the engine: reloading the model). launchd opens these files
# in append mode (verified on macOS 27: after truncation writes continue at offset 0, no hole), so
# copy-then-truncate works with no restart. Lines written between the copy and the truncation are
# lost; acceptable for these logs.
{ config, lib, pkgs, ... }:
let
  launchdLib = import ../../lib/launchd.nix;
  cfg = config.platform.logRotate;
  logDir = config.platform.logDir;
  rotate = pkgs.writeShellScript "log-rotate" ''
    set -u
    max=$(( ${toString cfg.maxSizeMB} * 1024 * 1024 ))
    keep=${toString cfg.keep}
    for f in ${logDir}/*.log; do
      [ -f "$f" ] || continue
      size=$(/usr/bin/stat -f %z "$f") || continue
      [ "$size" -gt "$max" ] || continue
      rm -f "$f.$keep.gz"
      i=$keep
      while [ "$i" -gt 1 ]; do
        p=$((i - 1))
        if [ -f "$f.$p.gz" ]; then mv -f "$f.$p.gz" "$f.$i.gz"; fi
        i=$p
      done
      if /bin/cp -p "$f" "$f.1" && : > "$f"; then
        ${pkgs.gzip}/bin/gzip -f "$f.1"
        echo "$(/bin/date '+%Y-%m-%dT%H:%M:%S') rotated $f ($size bytes)"
      else
        rm -f "$f.1"
        echo "$(/bin/date '+%Y-%m-%dT%H:%M:%S') could not rotate $f" >&2
      fi
    done
  '';
in
{
  options.platform.logRotate = {
    maxSizeMB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 50;
      description = "A log larger than this is rotated at the next hourly check.";
    };
    keep = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5;
      description = "Rotated, gzipped copies kept per log (<name>.log.1.gz is the newest).";
    };
  };

  # As the service account, which owns the log dir and the service logs. Logs written by root jobs
  # (tailscale serve, nix-gc) cannot be truncated by it and are skipped with a message; they are tiny.
  config.launchd.daemons.log-rotate.serviceConfig = {
    ProgramArguments = launchdLib.waitForNix { } [ "${rotate}" ];
    UserName = config.platform.serviceUser;
    StartInterval = 3600;
    StandardOutPath = "${logDir}/log-rotate.log";
    StandardErrorPath = "${logDir}/log-rotate.log";
  };
}
