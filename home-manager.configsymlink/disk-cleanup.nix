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
  watch = pkgs.writeShellScript "disk-cleanup-watch" ''
    export PATH=${lib.escapeShellArg path}
    exec ${pkgs.python3}/bin/python3 "$HOME/.dotfiles/bin/disk-cleanup" ${lib.escapeShellArgs args} --watch "$@"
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

  config = lib.mkIf cfg.enable (lib.mkMerge [
    (lib.mkIf (schedule.backend == "systemd") {
      systemd.user.services.disk-cleanup-watch = {
        Unit = {
          Description = "Monitor free space for disk cleanup";
          X-Restart-Triggers = [ (builtins.hashFile "sha256" ../bin/disk-cleanup) ];
        };
        Service = {
          ExecStart = "${watch}";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
    (lib.mkIf (schedule.backend == "cron") {
      dotfiles.schedule.jobs.disk-cleanup-watch = {
        description = "Monitor free space for one minute";
        command = "${watch} 60";
        schedule = { cron = "* * * * *"; systemd = "*:*"; };
      };
    })
  ]);
}
