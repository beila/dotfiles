{ lib, pkgs, gnomeSession, ... }:

let
  xsecurelockPatchedSource = pkgs.applyPatches {
    name = "xsecurelock-custom-source";
    src = pkgs.xsecurelock.src;
    patches = [
      ./patches/xsecurelock-ldap-username.patch
      ./patches/xsecurelock-auth-appearance.patch
    ];
  };
  xsecurelockWithMpv = pkgs.xsecurelock.overrideAttrs (old: {
    src = xsecurelockPatchedSource;
    buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.imlib2 ];
    configureFlags = (old.configureFlags or [ ]) ++ [
      "--with-mpv=${lib.getExe pkgs.mpv}"
    ];
  });
in
{
  xsession.windowManager.xmonad = {
    enable = true;
    enableContribAndExtras = true;
    extraPackages = hp: [ ];
  };

  home.packages = [
    (pkgs.writers.writePython3Bin "zmx-scratchpad-picker" {
      libraries = [ pkgs.python3Packages.xlib ];
      flakeIgnore = [ "E501" ];
    } (builtins.readFile ../xwindow/bin/zmx-scratchpad-picker.py))
    pkgs.xfce4-panel
    pkgs.xfconf
    pkgs.xss-lock
    xsecurelockWithMpv
  ];

  systemd.user.services.screen-locker = {
    Unit = {
      Description = "X11 idle and suspend screen locker";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      StartLimitIntervalSec = 0;
    };
    Service = {
      ExecStart = "${pkgs.bash}/bin/bash ${../xwindow/bin/screen-locker-daemon}";
      Environment = [
        "PATH=${
          lib.makeBinPath [
            pkgs.bash
            pkgs.brightnessctl
            pkgs.coreutils
            pkgs.util-linux
            pkgs.xset
            pkgs.xss-lock
            xsecurelockWithMpv
          ]
        }:/usr/bin:/bin"
      ];
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  home.activation.xsecurelockHostPam = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    helper="$HOME/.local/libexec/xsecurelock/authproto_pam-host"
    if ${lib.boolToString gnomeSession} || [[ -e /etc/pam.d/gnome-screensaver || -e "$helper" ]]; then
      PATH=/usr/bin:/bin:${
        lib.makeBinPath [
          pkgs.bash
          pkgs.coreutils
          pkgs.gawk
        ]
      } \
        "$HOME/.dotfiles/xwindow/bin/build-xsecurelock-authproto" \
        ${xsecurelockPatchedSource} \
        ${pkgs.linux-pam}/include \
        "$helper"
      ln -sfn ${xsecurelockWithMpv} "$HOME/.local/libexec/xsecurelock/package"
    else
      echo "XSecureLock host PAM helper is unconfigured on this host."
    fi
  '';

  # Register xfconfd with dbus/systemd so xfce4-panel can persist config.
  # Re-runs on every home-manager switch to keep symlinks pointing to the
  # current nix store path.
  home.activation.xfconfDbus = ''
    XFCONF_STORE=$(${pkgs.nix}/bin/nix-store -qR ${pkgs.xfconf} | grep xfconf | head -1)
    mkdir -p ~/.local/share/dbus-1/services ~/.config/systemd/user
    ln -sf "$XFCONF_STORE/share/dbus-1/services/org.xfce.Xfconf.service" ~/.local/share/dbus-1/services/
    ln -sf "$XFCONF_STORE/share/systemd/user/xfconfd.service" ~/.config/systemd/user/
    systemctl --user daemon-reload 2>/dev/null || true
  '';
}
