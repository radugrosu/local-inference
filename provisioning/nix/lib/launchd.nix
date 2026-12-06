# launchd starts daemons at boot before the separate /nix volume is mounted. A job whose program (or
# WorkingDirectory) is in /nix/store then fails to spawn; KeepAlive jobs recover on a retry, one-shot
# jobs (model-fetch) stay failed. nix-darwin's own `command` option guards against this with
# /bin/wait4path; jobs that set ProgramArguments directly must do it themselves, via this helper.
{
  # ProgramArguments that wait for /nix/store, optionally cd into `cwd` (use instead of
  # WorkingDirectory, which launchd applies before anything runs), then exec `args` unchanged.
  waitForNix =
    { cwd ? null }:
    args:
    [
      "/bin/sh" "-c"
      ("/bin/wait4path /nix/store && " + (if cwd == null then "" else "cd '${cwd}' && ") + ''exec "$@"'')
      "sh" # $0; args follow as "$@"
    ]
    ++ args;
}
