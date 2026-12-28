# home-manager — Context for AI Agent

Activated via `home-manager switch --impure --flake ~/.dotfiles/home-manager.configsymlink`.
`--impure` is required because the flake reads `$HOME` at eval time to resolve sibling repos.

## flake.nix

- Inputs: `nixpkgs`, `home-manager`, `nixGL`. Sibling repos (`private-dotfiles`, `work-dotfiles`) are NOT flake inputs — they're resolved at eval time from `$HOME` (see "Sibling repo resolution" below).
- `mkHost` builds a `homeManagerConfiguration` from shared modules + per-host extras. `nixFilesFrom` auto-loads root `.nix` files from both sibling repos as modules. `hosts/*.nix` (in `private-dotfiles/`) returns `homeConfigurations` attrset fragments keyed by `username@static-hostname`.
- `nix.conf` `warn-dirty = false` is required: jj always has uncommitted changes, and `nix eval`'s dirty-tree warning to stdout would otherwise pollute home-manager's string comparison.

## bare-aliases.nix

At eval time, reads `/etc/hostname` (FQDN and short form both tried) and exposes any `user@<live-host>` entry under bare `user`, so `home-manager switch --impure --flake .` (no explicit `#user@host`) auto-detects via `$USER`. Pure-eval-safe: empty `/etc/hostname` produces no aliases.

**Caveat**: the flake snapshot is read from git's index, so any new file under `home-manager.configsymlink/` (or new `hosts/<hostname>.nix`) needs `git add` before the next switch — jj's auto-snapshot does not bridge to the git index for `git+file://` flake inputs.

## home.nix

The Albert 35.2.0 package override adds `#include <QFileInfo>` to `filetypeicon.cpp` so the compiler can construct a `QFileInfo` object.

The Anki 26.11 package override adds the `meteorjson` wheel to the offline build search path for `orjson` 3.13.0.

In Glow's document view, `h` scrolls left and `l` scrolls right. The package override lets the viewer handle `h`. `Esc` and the left arrow return to the file list.

Packages, the unfree predicate (albert, Sublime Merge, Vivaldi, and 8 nvim plugins reclassified upstream — see "Flake update watchdog" in `script/AGENTS.md`), the `copyq` daemon, and `dotfiles.schedule.jobs` declarations (see `schedule.nix`). `rclone` supports the one-way, explicitly invoked `bin/dropbox-get` downloader; there is no Dropbox daemon, timer, or background mount. Anki is nixGL-wrapped so its Qt/OpenGL initialization works when launched from the desktop environment on non-NixOS hosts. Home Manager also generates Albert-visible `HojinAnki`, `InsukAnki`, `HarenAnki`, and `IrunAnki` desktop entries with isolated bases under `$XDG_DATA_HOME/Anki2-{Hojin,Insuk,Haren,Irun}`; the package's default `Anki` entry and `$XDG_DATA_HOME/Anki2` base remain unchanged. Sublime Merge supplies the `smerge` command used by jj's default merge editor. The installed `jj` package is a serialized wrapper around `pkgs.jujutsu`; see `script/AGENTS.md`.

`programs.direnv` and its `nix-direnv` integration are enabled so GUI-launched
editor processes can start selected LSP servers inside a buffer-local flake
environment through `direnv exec`; see `nvim.configsymlink/AGENTS.md`.

Vivaldi enables `proprietaryCodecs` so Nix links the compatible `libffmpeg.so` into the package. The plain package relies on Vivaldi's timed runtime downloader and failed before startup when the codec was not downloaded. It also passes `--disable-setuid-sandbox` because an immutable Nix-store helper cannot be root-owned mode `4755`; `system-deps.sh` installs `vivaldi.apparmor`, which grants `userns` only to Nix-store `vivaldi-bin` paths so Chromium's user-namespace sandbox remains enabled. `--gtk-version=3` keeps Chromium on the GTK version supplied by the Nix Vivaldi package; its GNOME default otherwise probes GTK4, which is absent from the package closure and prevents its IME context from reaching IBus.

Defines two inline derivations consumed by OSDs:

- `osd` — local Python package built from `xwindow/osd/` (Cairo + XShape primitives). Used by `battery-osd`, `zoom-osd`, `hangul-osd`, and `midway-osd`. Every window has an empty XShape input region so pointer input passes through. All display calls follow RandR topology changes by default and rebuild OSD windows after lid close/open or monitor connection changes. The SVG image backend and millimetre sibling offsets place the restored MW asset beside the Hangul slot without mixed-DPI drift.
- `osd-click-through` — lightweight Python/Xlib helper that applies the same empty input region to the title-matched dzen2 volume, brightness, and audio-device OSD windows.
- `jejuhallasan-ttf` — single `fetchurl` of one ttf from `google/fonts` (SIL OFL 1.1). Avoids `pkgs.google-fonts` (2.3 GB).

The `hangul-osd` `writeShellScriptBin` wrapper exports `GI_TYPELIB_PATH` (Pango / PangoCairo / cairo / IBus / harfbuzz typelibs from the nix store + the gobject-introspection wrapper for cairo's `cairo-1.0.typelib`, which Pango pulls in transitively) and `HANGUL_OSD_FONT_FILE` before exec'ing the inner `writePython3Bin` impl. Both env vars are required — see `xwindow/AGENTS.md` for the Pango/fontconfig rationale. The `midway-osd` wrapper exports the Rsvg typelibs, packaged `mw.svg`, packaged `bin/midway-status`, and its complete command PATH. The `hangul-osd`, `zoom-osd`, and `midway-osd` systemd units use `${config.home.path}/bin/...`, not the stable profile symlink, so a changed embedded implementation changes `ExecStart` and Home Manager restarts the daemon.

## network-rclone-mount.nix

Optional network-scoped rclone mount controlled by `dotfiles.networkRcloneMount`. `network-rclone-mount-watch.service` starts with the graphical session and runs `bin/network-unit-watch`, which immediately checks active NetworkManager connection profiles and then listens for D-Bus property changes. It starts `network-rclone-mount.service` only while the configured profile is active and stops it when the profile disappears or NetworkManager state cannot be read. The watcher uses Nix Bash but host `/usr/bin` clients for NetworkManager, D-Bus, and systemd so their versions match the running host daemons.

The mount runs in the foreground under systemd, creates its mount point before startup, receives `SIGINT` for a clean FUSE unmount, and restarts after failures only while the watcher keeps the unit requested. Its service PATH selects the host `/usr/bin/fusermount3`; the Nix-store helper cannot resolve this LDAP user and fails with `could not determine username`. The module is generic and contains no private network values; `private-dotfiles/hosts/taygeta.nix` supplies the home profile, Synology remote, and mount point.

## gnome.nix

- dconf settings (key repeat, mouse speed, Yaru cursor at size 64, Korean Sebeolsik 390, disable gnome-panel/desktop). GNOME Flashback's writable idle monitor and screensaver switches are disabled because `xss-lock` and XSecureLock own idle, manual, and suspend locking. Corporate dconf policy keeps the desktop timeout and lock keys read-only at 15 minutes; the X screensaver uses the same timeout. Yaru supplies a 96-pixel cursor asset at the session's 2× scale; the previous DMZ-White theme topped out at 48 pixels and ignored larger requested sizes. `~/.local/share/icons/Yaru` is an out-of-store link to `/usr/share/icons/Yaru`, because Nix `libXcursor` omits host icon directories from its compiled search path.
- GNOME housekeeping is enabled through `org/gnome/desktop/privacy`: `remove-old-trash-files = true` purges trash entries older than the shared `old-files-age = 30` day limit.
- IBus integration (`pkgs.ibus` for ABI-matched GTK3/GTK4 IM modules + `~/.config/environment.d/30-ibus.conf` for `GTK_IM_MODULE` etc.). `GTK_PATH` includes both `${pkgs.ibus}/lib/gtk-3.0` and `${pkgs.ibus}/lib/gtk-4.0`, but GTK3 runtime loading also requires an `immodules.cache`. `gnome.nix` mirrors NixOS's input-method module by running `gtk-query-immodules-3.0` with the IBus GTK3 path and installing the generated cache at `$profile/etc/gtk-3.0/immodules.cache`; Nix's patched GTK3 discovers it through `NIX_PROFILES`. Without that cache, Vivaldi reads GTK3's stock cache, which does not list `im-ibus.so`, so no key event reaches the IBus Hangul engine.
- gnome-flashback systemd drop-ins (xmonad session requires `gnome-flashback.target` + service-restart override).
- Declares `random-lockscreen` via `dotfiles.schedule.jobs` plus `hangul-osd`, `zoom-osd`, and `midway-osd` as `systemd.user.services.*` units (`PartOf=graphical-session.target`). All require the graphical session; hangul-osd additionally requires the panel-private interface on the IBus private message bus. Midway OSD watches cookie and shared-status cache changes and follows RandR monitor changes. It checks Midway and AEA through the shared status command every minute but filters AEA-only failures from its visual state. Every five seconds, it checks that a Midway-invalid renderer child still exists.

Taygeta's private host module enables `midway-remote-status.timer` for its graphical session. The timer wakes every minute to check the next refresh deadline. The panel and `midway-osd` read the local snapshot between SSH checks. A remote Midway expiry can turn the `W` in the paired OSD glyph red while the workstation is offline.

## schedule.nix

`disk-cleanup.nix` schedules `disk-cleanup --check` every two minutes on each configured host. The systemd backend installs `disk-cleanup.timer` and a user service with `Type=oneshot`. The cron backend executes the same command. The cleaner waits for low space to settle and runs once per incident. The first later check that sees the free-space target reached rearms it. Both backends return a failure status for cleaner errors or a missed target. The launcher uses the shared logger if the script fails before it can report the error. Set `dotfiles.diskCleanup.enable = false;` to opt out on one host. The `paths`, `low`, and `target` settings override the script defaults.

Cross-backend scheduler. One job declaration → one of two backends, picked per host:

- `dotfiles.schedule.backend = "systemd"` (default) emits `systemd.user.{services,timers}`.
- `"cron"` emits a managed crontab block via `install-crontab.sh` activation.

Per-job options: `enable`, `description`, `command` (with `%h` expansion for cron), `schedule.{systemd,cron}` (both required — no auto-translation), `nice`, `ioSchedulingClass` (mapped to `ionice -c` under cron), `randomizedDelaySec` (native systemd; emitted as `sleep $((RANDOM \% N))` under cron), `persistent` (native systemd; no-op under cron), `env` (per-job; `Environment=` under systemd, `/usr/bin/env KEY=VAL` prefix under cron).

Top-level `dotfiles.schedule.pathExtra` applies to **both** backends — it's the single source of truth for the job PATH (cron header line; `Environment=PATH=` on each systemd service). Needed because both run with a stripped PATH: cron defaults to `/usr/bin:/bin`, and the systemd user manager's PATH is a login-time snapshot that omits what interactive shells prepend. Default covers `~/.toolbox/bin` (first — version-stable claude/kiro-cli shims that `commit-msg` shells out to; the `~/.local/bin` kiro-cli shim pins a version path toolbox deletes on auto-update, so it's listed after and gets shadowed), `~/.nix-profile/bin`, `/nix/var/nix/profiles/default/bin`, `~/.local/bin`, `/run/current-system/sw/bin`, `/usr/local/bin`. Top-level `dotfiles.schedule.environment` is cron-only; systemd mode otherwise picks env from `~/.config/environment.d/` (managed by `private-dotfiles/logger.nix`, which mirrors `LOG_ROOT`/`LOG_REL_BASE` into `dotfiles.schedule.environment` so cron jobs see the same env).

Systemd-backed jobs are timer-driven oneshots with `X-RestartIfChanged=false`. Home Manager can reload a changed unit immediately, but it does not stop and restart a job already in progress; that run finishes under its original definition and the next timer trigger uses the new one. This also prevents a long `sync-repos` run from blocking an unrelated `home-manager switch`.

**Why this exists**: nix systemd ≥256 hard-requires cgroup v2 — `systemd --user` exits silently with rc=1 after `statfs("/sys/fs/cgroup/")` returns `TMPFS_MAGIC` instead of `CGROUP2_SUPER_MAGIC`. Switching the host to cgroup v2 needs a kernel cmdline change (`systemd.unified_cgroup_hierarchy=1`) and a reboot, neither feasible on every host (e.g. managed images). cron is universal and good enough for the scheduling features we use.

## install-crontab.sh

Activation helper for the cron backend. Reads existing crontab, strips any prior `# >>> home-manager managed (dotfiles.schedule) >>>` … `# <<< home-manager managed (dotfiles.schedule) <<<` block via awk, appends the new block, installs via `crontab -`. Marker contract preserves user-edited entries outside the block. Idempotent (`cmp -s` skips reinstalling identical content). Activation prepends `/usr/bin:/usr/sbin` to PATH so the system `crontab(1)` is found from home-manager's minimal-PATH activation env.

## neovide.nix

nixGL-wrapped neovide (GPU access on non-NixOS), font-copying activation (JetBrains Mono + Nerd Font + Source Code Pro for neovide's default fallback).

The desktop entry passes `%F` as a separate argument to a login-shell script. Launching Neovide from the application menu restores the saved Neovim session. Opening selected files passes each path as one argument.

Neovide 0.17.1 has a conditional source/vendor hash correction from upstream nixpkgs commit `2cc8df2292378410e3026c1bb4df5f56144a5425`. The broken package reused Skia's hash for both the Neovide source and Cargo dependencies, so Nix supplied Skia as the source and failed to find `Cargo.lock`. The correction applies only while version 0.17.1 has that incorrect source hash; fixed upstream packages pass through unchanged.

## nvim.nix

neovim (default editor, vi/vim aliases). hm-generated.lua approach: the module's `nvim/init.lua` output is disabled (`mkForce false`) and the nix-computed `programs.neovim.initLua` (lua paths, provider flags, sibling-module appends like `work-dotfiles/nvim-amazon.nix`) is written to `nvim/lua/hm-generated.lua` (gitignored) instead; the git-tracked `nvim.configsymlink/init.lua` loads it via `pcall(require, 'hm-generated')` at the top. Dev tool packages (LSPs, linters, formatters, DAP deps), rustaceanvim. See `nvim.configsymlink/AGENTS.md`.

The `clang-tools` package is installed through a small `symlinkJoin` wrapper package. LLVM 21's generated launchers declare `#!/bin/sh` while using Bash-only syntax; on non-NixOS hosts where `/bin/sh` is `dash`, the wrapper package routes those launchers through Nix's Bash without rebuilding LLVM. This covers command-line `clang-format`/`jj fix` and Neovim's `clangd`.

The `cmake-format` 0.6.13 and `cmake-lint` 1.4.3 overrides set the derivations' `pname` values to `cmakelang` and `cmakelint` to match the Python package metadata. Nix checks these names during the build.

## picom.nix

Picom uses VSync so XRender presents frames through the X Present extension. Direct drawing can overwrite part of XSecureLock's wallpaper when a notification appears or closes. The affected rectangle then shows the locker's “INCOMPATIBLE COMPOSITOR, PLEASE FIX!” pattern.

picom compositor for focused-window glow. xrender backend (no GL/nixGL needed), shadow-only. Focused window gets a centred `#F8BB3D` glow (radius 14, full opacity, offset = −radius); unfocused/docks/notifications/dzen excluded via `shadowExclude`. `use-ewmh-active-win = true` reads `_NET_ACTIVE_WINDOW` for correct multi-monitor focus detection. Paired with xmonad's `raiseFocused` logHook (which raises the focused window in X stacking order so the glow paints above tiled neighbors). See `xwindow/AGENTS.md`.

## xmonad.nix

The module installs `zmx-scratchpad-picker` with Python Xlib for the shared keyd Alt hold bindings in XMonad.

xmonad + contrib via nix 0.18, xfce4-panel + xfconf, and the xfconf DBus
activation hook. It installs `xss-lock` and an XSecureLock build whose
`saver_mpv` helper embeds the Nix `mpv` path. An appearance patch adds monitor
placement percentages and a wallpaper blend for the password dialog. Imlib2
draws the wallpaper portion directly, so text stays opaque and compositor
opacity rules are unnecessary. The runner places the dialog near the bottom
centre with a 50% background colour; an unavailable image leaves it opaque.
The build has an LDAP username
fallback because Nix glibc cannot resolve the host account. The launcher gets
the username from the host `/usr/bin/id`. The `xsecurelockHostPam` activation
builds only `authproto_pam` with `/usr/bin/gcc` and host `libpam.so.0`, so it can
load the host SSSD modules. GNOME hosts require this helper. Other hosts install
it when the GNOME screensaver PAM service exists and recheck it on every activation
if the helper was previously installed. `screen-locker.service` starts with the graphical
session and restarts the idle-lock daemon after an exit. It supplies explicit
Nix tool paths and retains the 15-minute idle timeout. XMonad starts this
service instead of creating an unsupervised daemon. The activation also sets
`~/.local/libexec/xsecurelock/package` to this XSecureLock build. The runner
prefers that link when it exists. A scoped `nix build --out-link` can update
the locker without activating unrelated Home Manager changes.
See `xwindow/AGENTS.md`.

## xdg.nix

The `firefox-container` desktop entry handles HTTP and HTTPS links. Its
launcher derives the container name from the domain or hostname so loopback
previews on different ports share the same container.

## zmx.nix

Official zmx release archive (session persistence). Source build via zmx's flake fails because `zig2nix` cannot vendor ghostty's `git+https?ref=HEAD` dependency. Keep the pin current: 0.5.0 could leave an abruptly disconnected client recorded as leader, causing Kitty CSI-u Control-key sequences such as `99;5u` to leak instead of reaching the foreground TUI; the stale-leader fix shipped after upstream PR #141 and is present in the current 0.8.1 pin. This does not eliminate every protocol-state mismatch: upstream still documents keyboard-mode restoration after reattach as a known issue, so Ghostty forces legacy bytes for the affected Control keys (see `ghostty.configsymlink/AGENTS.md`). Also declares `zmx-history.service` under `default.target`; it runs `bin/zmx-history` with the exact packaged zmx path so bounded scrollback snapshots and cwd metadata survive process crashes and forced reboots. See `bin/AGENTS.md`.

## system-deps.sh

**Bootstrap-only** (run from `script/install`, NOT `home-manager switch`).

- Detects package manager (dnf/yum preferred for Amazon Linux). Installs GNOME + xmonad session files when `gnome-session` is present.
- Copies keyd configs to `/etc/keyd` and enables the service when `/dev/input` exists. Runs `loginctl enable-linger`.
- Idempotently patches `/usr/share/X11/xkb/symbols/inet`.
  - Key codes 197/198/202 map to `F19`/`F20`/`F24`.
  - F19 triggers XMonad's Telegram Web Control+C fallback.
  - F20/F24 support neovide.
  - The durable patch survives `setxkbmap` calls from IBus.
  - See `keyd/AGENTS.md`.
- Installs `bwrap-codex.apparmor` and `vivaldi.apparmor` when Ubuntu's AppArmor user-namespace restriction is active. They allow `/usr/bin/bwrap` and Nix-store Vivaldi binaries to initialize their sandboxes without disabling the host-wide restriction.
- On non-NixOS hosts with a setuid `/usr/bin/fusermount3`, installs `/etc/tmpfiles.d/fusermount-wrapper.conf`, which links `/run/wrappers/bin/fusermount3` to the host helper at every boot. Nix libfuse and fuser-based tools such as `nix run github:fzakaria/omnibin` check that NixOS wrapper path before PATH; otherwise they reach the non-setuid Nix-store helper, which fails with `could not determine username`. Only that file is created, so other `/run/wrappers/bin` consumers (`unix_chkpwd`, `pkexec`) keep their current fallback behaviour.

**Re-run `script/install` after `apt upgrade xkeyboard-config`** since the package may overwrite the file (backup at `inet.dotfiles-bak`).

## Sibling repo resolution

`private-dotfiles` and `work-dotfiles` are gitignored sibling repos resolved at flake eval time via `builtins.getEnv "HOME"` — that's why `--impure` is required. A sentinel path falls back to empty when unavailable, so pure eval still succeeds. See each sibling's own `AGENTS.md` for layout.

## Known gotchas

- **Nix flakes and gitignored content**: flakes copy git-tracked source tree to store. `getEnv "HOME"` + `--impure` keeps `flake.lock` portable; the alternative (`git+file://` input) bakes a per-machine path into `flake.lock`.
- **xfconf needs dbus service registration** — handled by Home Manager activation.
- **Fonts need copying to `~/.local/share/fonts`** for neovide / dzen2 (skia / dzen2 don't read nix font paths).
- **Nix-installed GTK apps don't show in xfce4-panel systray** (library mismatch).
