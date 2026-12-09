{ config, lib, pkgs, ... }:

let
  cfg = config.dotfiles.diskCleanup;
  schedule = config.dotfiles.schedule;
  args = lib.concatMap (path: [ "--path" path ]) cfg.paths
    ++ lib.optionals (cfg.low != null) [ "--low" cfg.low ]
    ++ lib.optionals (cfg.target != null) [ "--target" cfg.target ];
  path = lib.concatStringsSep ":" (
    [ (lib.makeBinPath [ pkgs.ccache pkgs.trash-cli ]) ] ++ schedule.pathExtra ++ [ "/usr/bin" "/bin" ]
  );
  check = pkgs.writeShellScript "disk-cleanup-check" ''
    export PATH=${lib.escapeShellArg path}
    export DOTFILES_ROOT="$HOME/.dotfiles"
    export LOG_NOTIFY_WAIT=1
    if DISK_CLEANUP_SCHEDULED=1 ${pkgs.python3}/bin/python3 "$DOTFILES_ROOT/bin/disk-cleanup" --check ${lib.escapeShellArgs args}; then
      exit 0
    else
      rc=$?
    fi
    # The cleaner uses EX_TEMPFAIL after it reports an error.
    if [ "$rc" -eq 75 ]; then exit 1; fi
    LOG_TAG=disk-cleanup LOG_NOTIFY_KEY="launch $HOSTNAME $rc" \
      "$DOTFILES_ROOT/script/logger/bin/dlog" ERROR "Scheduled disk check exited with status $rc before reporting a result."
    exit "$rc"
  '';
in
{
  options.dotfiles.diskCleanup = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Monitor free disk space and run the cleaners below the configured threshold.";
    };
    paths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Watch the filesystems containing these paths. An empty list uses the script defaults.";
    };
    low = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Start cleanup below this free space, such as 30GiB or 5%.";
    };
    target = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Stop when this much space is free, such as 50GiB or 10%.";
    };
  };

  config = lib.mkIf cfg.enable {
    dotfiles.schedule.jobs.disk-cleanup = {
      description = "Check disk space for automatic recovery";
      command = "${check}";
      schedule = { cron = "*/2 * * * *"; systemd = "*:0/2"; };
      accuracySec = 1;
    };
  };
}
