# xwindow / xmonad — Context for AI Agent

xmonad is the window manager. `xwindow/xmonad.symlink/xmonad.hs` is symlinked to `~/.xmonad/`. xfce4-panel runs alongside it (built via `home-manager.configsymlink/xmonad.nix`).

## Build

`~/.xmonad/build` uses `$XMONAD_GHC` (set by the nix xmonad wrapper, GHC with xmonad packages); falls back to PATH `ghc`. `set -euo pipefail` + `${1:?}` guard prevents creating misnamed binaries if the output path is missing.

## Tests

`bash xwindow/test_xmonad.sh` compiles the real configuration together with `xmonad.symlink/test/XMonadConfigTest.hs` using the package-aware GHC from the xmonad wrapper. The characterization suite covers pure title composition, portrait/landscape scratchpad geometry, hidden/visible workspace switching, and configuration invariants such as the absence of the inherited Super+B strut toggle.

`bash xwindow/test_xmonad_dock.sh` runs the real layout, startup, focus-restacking, Zoom window, and lock-screen OSD hooks inside Xephyr with a synthetic 48px EWMH dock. It checks that Ghostty's tag disappears when the title changes to Neovim and returns when the shell prompt appears. It uses `xwd` to verify that distinct Hangul characters produce distinct rendered glyphs in the tag. It covers strut toggling and restart recovery plus the normal-client and Firefox focus-restacking cases. A focus change while locked must leave both tiled and floating applications below the lock window. Normal focus raises resume after unlock. The test also checks both Zoom notification signatures and the OSD stacking order when either the lock state or the lock window arrives first.

`bash xwindow/test_lock_screen.sh`, `bash xwindow/test_xsecurelock_run.sh`,
and `bash xwindow/test_screen_locker_daemon.sh` cover manual lock routing,
post-grab state publication, fail-open behavior, and idle-lock coordination.
`bash xwindow/test_xsecurelock_authproto.sh` covers the password-dialog
brightness minimum, password-pipe isolation, and brightness failures.
`bash xwindow/test_xsecurelock_appearance.sh /path/to/xsecurelock` verifies
dialog placement, wallpaper blending, opaque text, image fallback, and
password handling in a separate Xephyr display.

Shared workspace, scratchpad, Ghostty-class, and focus-color identifiers live in `xmonad.symlink/lib/XMonadConfig/Constants.hs`. Scratchpads use the typed `ScratchpadSlot` instead of passing `"ghostty1"`/`"ghostty2"` strings through toggle logic.

`xmonad.symlink/lib/XMonadConfig/Scratchpad.hs` contains the pure scratchpad rectangle calculation and state-to-action decision table. `scratchpadToggle` observes XMonad state and executes the returned action; the seven supported missing/fullscreen/floating states are covered by unit tests.

`xmonad.symlink/lib/XMonadConfig/Monitors.hs` contains pure output-name/EDID classification and offscreen-window rescue policy. XRandR and `/sys/class/drm` access remain in `xmonad.hs`; tests cover known monitor vendors and the rescue policy's size, desktop-edge, and negative-coordinate boundaries.

`xmonad.symlink/lib/XMonadConfig/Workspaces.hs` contains the screen-order-preserving `greedyViewNoSwap` transformation. Tests cover both hidden and already-visible target workspaces.

`xmonad.symlink/lib/XMonadConfig/Stacking.hs` contains the pure focused-window restacking policy. Tests lock in the Firefox and floating-window exclusions.

`xmonad.symlink/lib/XMonadConfig/WindowTags.hs` owns title-tag metrics, cache state, painting, refresh events, and restart cleanup. Its cache uses the `WindowTagEntry` record rather than an opaque tuple; pure session-title composition remains unit tested.

`xmonad.symlink/lib/XMonadConfig/Hooks.hs` owns focused-window and OSD restacking, lock-screen Hangul OSD restacking, root-property event subscription, Zoom fullscreen correction, late-property floating/focus correction for the Zoom join popup, offscreen rescue, dynamic Zoom-video following, and EWMH fullscreen advertisement. `xmonad.hs` keeps start-up, event, and log hook order explicit.

## HLS

`hie.yaml` + `.hie-bios` cradle points HLS to `$XMONAD_GHC` package db; HLS and GHC are installed from the same `haskellPackages` set in `home-manager.configsymlink/nvim.nix` to keep versions in sync.

## Borders (focus indicator)

`borderWidth = 1`, `focusedBorderColor = "#F8BB3D"` (LEGO orange, same accent as hangul-osd), `normalBorderColor = "#1d1d1d"`, `smartBorders` in the layoutHook. Paired with a picom glow (see `home-manager.configsymlink/picom.nix`) — the thin solid border gives a crisp edge while picom's focused-only centred shadow (radius 14, `#F8BB3D`, full opacity) adds a soft gradient halo that starts at border colour and fades over ~14px.

- **Unfocused is "invisible colour", not 0px**: xmonad keeps the window footprint constant, so toggling border width between 0 and N resizes the client by 2×N on every focus change — terminals get SIGWINCH and re-wrap, and focus-follows-mouse makes that fire on every mouse sweep. Painting the border near-black instead keeps geometry stable; the cost is a 2×1px dark seam at unfocused–unfocused junctions.
- **`smartBorders`** (not `lessBorders` with a custom strategy) already does the wanted thing: hides the border only when there's a single window _and_ a single screen, so with multiple monitors the focused screen stays identifiable. Its width toggle only fires when the window count changes, which is rare enough that the resize is acceptable.
- **Picom (compositor)**: `home-manager.configsymlink/picom.nix` — xrender backend (no GL, no nixGL wrapper needed), shadow-only config. Only the focused window gets a shadow; unfocused, docks, notifications, and dzen OSDs are excluded. The shadow is centred (offset = −radius) so it reads as a glow, not a drop-shadow. `use-ewmh-active-win = true` ensures picom reads `_NET_ACTIVE_WINDOW` (which xmonad sets correctly) rather than relying on X11 FocusIn/Out events (which can falsely mark windows on inactive monitors as focused). `crop-shadow-to-monitor = true` clips the glow at the monitor edge — otherwise a fullscreen window's halo bleeds onto the adjacent monitor and reads as a false focus indicator there. Runs under `graphical-session.target`.
- **`raiseFocused`** checks `_XMONAD_SCREEN_LOCKED` on focus changes. While unlocked, it raises the focused tiled window and then the floating windows. While locked, it skips both raises. Picom draws a window's shadow at that window's Z-level, so without the focus raise, the glow is hidden wherever a higher-stacked tiled neighbor overlaps the shadow zone. Firefox is excluded because restacking its X11 window against the XFCE dock produces stale duplicated bands in its rendered surface. `windowTags` then raises each visible title tag above its client.
- **`raiseOsdWindows`** (last in logHook): re-raises override-redirect windows whose resource class is `osd` after focused clients and title tags. Persistent Hangul OSD windows otherwise become permanently covered on the first focus change after they are mapped; one-shot OSDs can be covered before their timeout for the same reason. Resource class keeps all library OSDs grouped while resource name identifies a specific OSD. The logHook raises only a cached `OsdWindows` set, without class queries. `trackOsdWindowsHook` classifies each window one time on `MapNotify` and removes it on unmap or destroy. One root scan seeds the set after a start or restart. The previous per-logHook `queryTree` plus a `WM_CLASS` round trip for each root child (~110 windows) ran on every client title change. An agent spinner in a terminal title (~10 Hz) then kept XMonad saturated, so key bindings such as brightness ran 10+ seconds late.
- **Lock-screen OSD stacking**: During initialization, XMonad adds `PropertyChangeMask` to its existing root event mask so `_XMONAD_SCREEN_LOCKED` updates reach the event hooks. When that property becomes active, and after any window maps while locked, `raiseOsdOnLockHook` re-raises every window whose resource class is `osd`. This covers Hangul, Midway, Zoom, battery, volume, brightness, and audio-device OSDs regardless of whether the lock state, lock window, or OSD maps first. OSD input regions remain empty, so the overlays do not intercept lock-screen input.
- **Fail-safe X11 locker**: `screen-locker-daemon` configures a 15-minute X
  screensaver timeout and runs `xss-lock -l`, which coordinates idle locks and
  suspend inhibition. Home Manager runs it as `screen-locker.service`, starts
  it with the graphical session, and restarts it five seconds after an exit.
  XMonad starts the same service instead of an unsupervised process.
  The service uses explicit Nix tool paths. When `XDG_SESSION_ID` is absent,
  the daemon reads the user's `Display` property with `/usr/bin/loginctl`.
  This avoids unstable session-table columns and uses the host login tool,
  which can query the host login manager.
  Its locker is `xsecurelock-run`, backed by XSecureLock's
  separate grab, authentication, and saver processes. GNOME Flashback's idle
  monitor and screensaver modules are disabled, so two lockers cannot compete.
  The daemon passes the active login session ID explicitly because graphical
  process IDs on this workstation do not resolve through logind.
  The Nix XSecureLock build accepts a trusted username fallback for LDAP users.
  `xsecurelock-run` gets that value from the host `/usr/bin/id`. Home Manager
  builds `authproto_pam-host` with the host compiler and PAM library, so PAM can
  load the host SSSD modules. The runner refuses to lock if this helper is
  unavailable.
  The runner prefers `~/.local/libexec/xsecurelock/package/bin/xsecurelock`
  when it exists, then falls back to `xsecurelock` from PATH. Home Manager
  maintains the package link during activation. A scoped Nix build can update
  this link without a full Home Manager activation.
  A second unsafe GNOME lock occurred on 2026-10-31 through automatic idle
  activation, not Albert. GNOME reported the session as locked while Ghostty
  was active and XMonad accepted Super+2. This crossed the replacement
  threshold recorded after the 2026-10-25 incident.
- **Manual lock routing**: Both Albert's System → Lock action and XMonad's
  Super+Alt+L binding run `lock-screen`. It still waits for Albert to release
  focus. When `xss-lock` is running, it activates the X screensaver so the
  coordinator owns the lock lifecycle. It invokes `xsecurelock-run` directly
  only when the coordinator is absent.
- **Verified lock state**: XSecureLock runs a notifier only after it acquires
  the lock. The notifier sets `_XMONAD_SCREEN_LOCKED=1`; the parent clears it
  after XSecureLock exits. A failed grab therefore leaves the desktop visibly
  unlocked and never publishes a false locked state. A runtime `flock` blocks
  concurrent locker instances.
- **Notification repaints while locked**. Picom uses VSync to keep repaints
  behind XSecureLock's wallpaper. With VSync off, dismissing a notification
  can leave the locker's black-and-white backup cover visible in that area.
  Home Manager sets `services.picom.vSync` in `picom.nix`.
- **Lock wallpaper**: XSecureLock uses its `saver_mpv` helper. The helper reads
  the image path selected by `random-lockscreen` through
  `lockscreen-wallpaper`. The package override embeds the exact Nix `mpv` path.
  The helper falls back to the previous GNOME picture URI before the first new
  daily selection. `XSECURELOCK_VIDEOS_FLAGS="--panscan=0 --keepaspect=yes"`
  fits the whole image with black bars. The former `--panscan=1.0` filled the
  screen and cut the edges: a portrait photo on the landscape panel lost most of
  its height.
- **Lock password dialog**: The XSecureLock appearance patch places the dialog
  near the bottom centre of each monitor (`AUTH_X_PERCENT=50`,
  `AUTH_Y_PERCENT=80`). Its background uses 50% of the solid colour and 50%
  of the selected lock wallpaper, with fully opaque text. Imlib2 draws the
  matching portion of the fitted wallpaper into the dialog's background
  pixmap. This works above the compositor without making the desktop visible.
  A missing or unreadable image leaves the dialog opaque. The runner selects
  the wallpaper at lock startup; the next lock uses any updated image.
  Wallpaper lookup has a one-second timeout, so a stalled settings service
  cannot block the lock.
- **Password dialog brightness**: XSecureLock starts its authproto helper when
  the password dialog opens. `xsecurelock-run` therefore sets
  `XSECURELOCK_AUTHPROTO` to `xsecurelock-authproto` and passes the real PAM
  helper in `XSECURELOCK_RUN_REAL_AUTHPROTO`. The wrapper raises the
  `backlight` device to 5% when it is lower, then execs the PAM helper. It does
  not dim a brighter screen or restore the earlier value after the dialog closes.
  The brightness job runs detached with its standard streams on `/dev/null`,
  because the helper's standard input and output carry the password protocol.
  Each `brightnessctl` call has a one-second timeout, and a failure only skips
  the change. When the wrapper is not executable, the runner uses the PAM
  helper directly. `screen-locker.service` includes `brightnessctl` in its PATH.
  External monitors have no `backlight` device and are not changed.

## Window title tag (`windowTags`)

A title tag occupies the top-right half of each visible Ghostty window by default. XMonad removes it when the raw terminal title is `nvim`, ends in the shell's ` · nvim`, or ends in Neovim's ` - Nvim` (case-insensitive). This keeps the editor's entire tab line visible and clickable. The tag returns when the shell restores its prompt title.

The text is left-aligned so the leading session name remains visible when a long application title is clipped. Ghostty runs with `gtk-titlebar = false` and the panel has no task list, so the window title had nowhere to show. `zmx-select` stores the selected session in the UTF-8 `_ZMX_SESSION` property on Ghostty's `$WINDOWID`; `windowTags` prepends `[<session>]` to the current OSC title unless it is already present. The property keeps the session visible while a foreground TUI replaces `_NET_WM_NAME`, and after detach it remains set to the previous session while the picker displays `zmx`; it is cleared only on the initial picker before any attachment. The focused tag uses LEGO orange (`#F8BB3D`); inactive tags retain a visible `#C7CBD1` label and `#69717F` border on `#1d1d1d`.

- **One overlay path for tiled and floating windows**: `windowTags` queries visible windows by Ghostty class and keeps one override-redirect `XMonad.Util.XUtils` window per client. This avoids `XMonad.Layout.Decoration`'s fixed, serialized theme and needs no per-workspace layout reset after a size or colour change.
- **Focus and composed title are part of the cache key**: the cache stores client rectangle, the OSC title composed with `_ZMX_SESSION`, focus state, and `TagMetrics`. Omitting focus previously left a newly focused scratchpad painted with the low-contrast inactive style until its title or geometry changed; including the composed title repaints immediately when either input changes.
- **Hangul font fallback**: the Xft font list puts JetBrainsMono Nerd Font first and LXGW WenKai Mono second, as in Ghostty. Both fonts use the same point size and DPI.
- **DPI scaling is applied once**: `xmonad.tag.fontSize` uses Xft point units, so it is not multiplied manually. The current `Xft.dpi` is included explicitly in the font pattern, while the pixel-based tag height scales from its 96-DPI base of `24`. Manually scaling both the point size and the height previously doubled the font scale after a metric refresh. Hard floors of `11` points and `24` pixels prevent stale resources such as the former `4.5`/`9` settings from shrinking the tag. Width is always derived from the current client geometry.
- **Live metric refresh repaints synchronously**: `TagMetricsState` is loaded at startup, after RandR rescreen events, and whenever the root window's `RESOURCE_MANAGER` property changes. Each refresh immediately resizes and repaints visible tags, so they cannot remain at the 96-DPI defaults until a later focus or layout event. This lets `xrdb -merge` update tags without restarting xmonad; keys are `xmonad.tag.{fontSize,height}`.
- **Lock-screen suppression**: `xsecurelock-run` sets the root-window
  `_XMONAD_SCREEN_LOCKED` property only after XSecureLock confirms the grab.
  `windowTags` destroys all title overlays while that property is active and
  recreates them on unlock, preventing override-redirect tags from appearing
  over the lock screen.
- **Stacking and cleanup**: `windowTags` runs after `raiseFocused`, raises each tag above its client, and removes tags for windows that are no longer visible. `cleanStrayTags` removes the current `xmonad-window-tag` class plus old `xmonad-float-tag`/`xmonad-decoration` windows after a restart, then resets `WindowTags`; logHook can run before startup cleanup, so retaining those destroyed XIDs would prevent recreation.

## ManageHook

- **Anki focus rule** — `className =? "Anki"` explicitly focuses a newly managed Anki window. Qt maps Anki normally on the current workspace but does not take focus here; under a full-window layout that leaves it completely hidden behind the focused client and looks like launch failed.

Split into: `floatRules`, `browserRules`, `mailRules`, `editorRules`, `calendarRules`, `meetingRules`, `messengerRules`.

These application-specific rules live in `xmonad.symlink/lib/XMonadConfig/WindowRules.hs`. `xmonad.hs` keeps the composition with GNOME, dock, and scratchpad hooks visible because their ordering is part of the top-level window-manager behavior.

## Hooks

- `rescueOffscreenHook` — catches floating windows that move themselves offscreen (e.g. Zoom bug) via `ConfigureEvent` and snaps them back.
- `stripZoomFullscreenHook` — forces Zoom "Meeting" windows to stay tiled. Zoom renames the window to "Meeting" _after_ ManageHook runs, so the event hook watches `PropertyNotify` on `_NET_WM_STATE`, `_NET_WM_NAME`, `WM_NAME`; strips `_NET_WM_STATE_FULLSCREEN` and re-sinks via `W.sink`. Paired with `setEwmhFullscreenHooks`: fullscreen hook returns `idHook` for zoom+Meeting (default `doFullFloat` otherwise).
- `floatZoomJoinPopupHook` — floats and shifts the small `Zoom Workplace` window containing the Join button to `8:meeting` when its title and topmost-state properties arrive after ManageHook. The shared `zoomJoinPopupQuery` also handles clients whose final properties are ready before the initial map.
- `monitorHotplugCfg` / `hideNSPWorkspace` — swaps NSP off visible screens and refreshes title-tag DPI metrics after monitor hotplug.
- `greedyViewNoSwap` — workspace switch variant that swaps visible screens but not hidden.

## xmonad key bindings

- Super tap → `xwindow/bin/albert-toggle`, which toggles Albert or starts and shows it if its process has exited
- Alt_L tap → ghostty scratchpad 1 (adaptive half-screen)
- Alt_R tap → ghostty scratchpad 2 (adaptive half-screen)
- Hold left or right Alt alone for 150 milliseconds to bring forward that side's Ghostty. An attached client opens its picker. Keep Alt down until 1.2 seconds to recall its previous running session. If the scratchpad started in a picker with history, it recalls a session once at the first threshold. A new scratchpad starts in its initial picker. On the Kinesis, use the End or PgDn thumb key.
- Volume keys → `volume-osd`
- Brightness keys → `brightness-osd` (5% steps ≤20%, 10% above)
- Super+VolumeUp → `cycle-audio-output`
- Super+VolumeDown → `cycle-audio-input`
- With exactly one internal and one external display, Super+W → internal and Super+E → external
- Other topologies retain Super+W/E/R → left/middle/right by screen x-position, unless a work Dell or Samsung display is active
- At work, Super+W → Dell, Super+E → Samsung, and Super+R → laptop
- Super+Shift+W/E/R → move the focused window to the monitor selected by the corresponding Super+W/E/R binding
- Super+N → `W.view` (focus workspace without swapping monitors)
- Ctrl+Super+N → `W.greedyView` (bring workspace to current monitor)
- Super+Shift+Enter → gnome-terminal
- Super+Alt+L → guarded XSecureLock activation through `xwindow/bin/lock-screen`
- Super+\` / Super+= → next screen
- Super+0 → next empty workspace
- Super+S → `scrot -s` selection screenshot to clipboard (image/png via xclip)
- Super+C / Super+V → universal copy/paste via `macro(copy f24 f19)` / `macro(paste f20)`.
  - XMonad consumes F19 and sends targeted Control+C only to Telegram Web in Firefox.
  - XMonad consumes F20 for image paste into wrapped Codex/Claude sessions in
    Ghostty. It forwards F20 to Neovide so its existing mapping still works.
    Normal text paste remains Ghostty's XF86Paste action. See `bin/AGENTS.md`.
  - See `keyd/AGENTS.md`.
- Super+Shift+V → `copyq toggle` (clipboard history)

## OSD library (`xwindow/osd/`)

Local Python package built via `pkgs.python3Packages.buildPythonPackage` in `home.nix`. Provides cairo + XShape primitives:

- `OSDStyle` — dataclass: colours, font, layout, anchor, multi-monitor sizing
- `render_surface(text, w, h, style, monitor_mm=None)` → `cairo.ImageSurface`
- `display_on_all_monitors(text, duration, style, resource_name="osd", follow_monitor_changes=True)` — show on every monitor; resource class remains `osd`, while the resource name identifies a specific overlay
- `get_monitors(d, root)` — active monitor rects, 6-tuple `(x, y, w_px, h_px, w_mm, h_mm)`; mm is 0 when EDID didn't report it.

Renders text with Cairo (configurable fill / outline / drop shadow), then displays in override-redirect X windows whose XShape mask is derived from the rendered alpha channel — the "background" is genuinely transparent (XShape clips). Every window also receives an empty XShape `Input` region, so mouse and touch input pass through to the application below without changing the visible bounding shape. Works without a compositor. Multi-monitor: one window per active CRTC. Splits Cairo→X `PutImage` calls into row chunks because python-xlib doesn't use `BIG-REQUESTS` (16-bit length cap → ~256 KB per request). Catches `SIGTERM`/`SIGINT` for clean window teardown.

- **Sizing**: `width_frac`/`height_frac` (fraction of monitor) OR `width_mm`/`height_mm` (absolute mm — same physical size across monitors with different pixel densities; falls back to 96 DPI when EDID mm isn't available). hangul-osd and midway-osd use mm; battery-osd uses frac.
- **Topology following by default**: every `display_on_all_monitors(...)` call subscribes to RandR screen/CRTC/output changes and rebuilds every OSD window from the current active-monitor geometry. Persistent Hangul and Midway indicators and one-shot battery and Zoom overlays therefore survive lid close/open and monitor connection changes. Callers can explicitly pass `follow_monitor_changes=False` only when a static snapshot is required.
- **Follow loop drains the internal event queue before selecting, and rebuilds only on RandR events (two python-xlib gotchas)**: the loop must call `d.pending_events()` and process any queued events _before_ blocking on `select(d.fileno())`. python-xlib buffers events in an internal queue, and the `d.sync()` inside `create_windows()`/`destroy_windows()` does a non-blocking socket read — so a RandR event arriving mid-rebuild lands in that queue and leaves the fd **not readable**. Selecting on the raw fd alone then blocks forever with the event stranded. Because one monitor change emits several events back-to-back (Output/Crtc/Screen), the event carrying the _final_ geometry is the one most often swallowed, so the OSD sticks on an intermediate/old layout — observed as a single mis-placed Midway window with its child at 0% CPU blocked in `select` after a DisplayLink topology change. **Second gotcha**: the loop must rebuild ONLY for RandR events, not for every drained event. Mapping our own OSD windows (they carry `ExposureMask`) makes the server queue Expose events, which `create_windows()`'s `d.sync()` then pulls into the internal queue. Rebuilding on any drained event turns our own Expose into a trigger and the OSD destroys/recreates itself ~15 times a second — visible flicker, worst on the large centred meeting/zoom overlay. Only RandR extension input is selected, so any non-core event (`type >= X.LASTEvent`) is a topology change; core events like Expose (type 12) are drained and ignored. Fix: `if not d.pending_events(): select(...)`, then drain the queue setting `topology_changed` only on `type >= X.LASTEvent`, and rebuild only when that flag is set.
- **Topology regression test**: `python3 xwindow/test_osd.py` covers three cases: (1) an fd-readable RandR event rebuilds windows for the current monitors; (2) a RandR event that is only in python-xlib's internal queue (fd never readable) still drives a rebuild — the guard for the stranded-event bug; (3) a non-RandR (Expose) event does NOT rebuild — the guard for the self-Expose flicker. Cases 2 and 3 each fail against their respective pre-fix loops.
- **Anchoring**: `anchor_y` (`top|center|bottom`) + `offset_y_frac`, mirrored for `anchor_x` + `offset_x_frac`. Physical `offset_x_mm`/`offset_y_mm` values stack on top; `sibling_offset_mm(reference, gap)` places a right-anchored box immediately left of a millimetre-sized reference. `HANGUL_SLOT_*` constants are the shared top-right geometry used by the Midway sibling.
- **Image backend**: `image_file` paints a pre-outlined SVG through librsvg instead of laying out text. The vector is scaled at the target monitor's native pixel dimensions and `fill_alpha` remains the opacity control. Midway uses the committed `osd/assets/mw.svg`, avoiding a runtime font dependency.
- **Font backend**: `use_pango=False` (default) uses cairo's toy font API — fast but family matching is fragile in sessions with elaborate fontconfig fallback chains. `use_pango=True` routes through Pango/PangoCairo for reliable fontconfig + harfbuzz matching, ~50–100 ms slower per render. Set `font_file=<path>` together with `use_pango=True` to register a ttf as an application-private font via `FcConfigAppFontAddFile` — this is what makes JejuHallasan visible to Pango despite incomplete `en` glyph coverage.
- **Alpha caveat**: `fill_alpha` < 1.0 is a brightness multiplier under X11 without a compositor (cairo premultiplies; X11 strips alpha). Real translucency needs picom or similar.
- **XShape threshold**: pixels with alpha ≥ `style.alpha_threshold` (default 128) become opaque; everything below is clipped. Drop shadows at α=0.7 therefore appear as solid coloured regions, not transparent fades — set `shadow_rgba=None` for a glyph-only look.
- **Scanline padding (BadLength trap)**: the 1-bit XShape mask is built in `_make_shape_mask` and uploaded via `PutImage`. X11 requires every XYBitmap scanline to be padded to `bitmap_format_scanline_pad` (32 bits on every modern server), and the server derives the request's expected byte length from that padding. Padding rows only to whole _bytes_ (`(iw+7)//8`) makes the buffer shorter than the header claims → `Xlib.error.BadLength` on opcode 72 (PutImage), one per monitor, and **no OSD appears** (PNG/`render_surface` paths are unaffected since they never hit X). Both `_make_shape_mask` and the `_chunked_put_image` `bytes_per_row` arg must round to 4 bytes: `((iw+31)//32)*4`. This stayed hidden until a glyph size produced a mask width that wasn't a multiple of 32 px. The ZPixmap (colour) upload is naturally 4-byte aligned (`iw*4`), so only the mask path is affected.

## Audio / brightness OSDs

All OSD foreground and fill accents use named LEGO colours. The shared dark
`#0d0d1a` dzen background is neutral chrome rather than an accent, so it is
outside this palette convention.

Three independent dzen2 popups using FIFOs (no flicker on rapid presses):

- `bin/volume-osd` — LEGO Bright Green `#58AB41`, y=100
- `bin/cycle-audio-output` (`/tmp/audio-out-osd-fifo`) — LEGO Bright Bluish Green `#069D9F`, y=210
- `bin/cycle-audio-input` (`/tmp/audio-in-osd-fifo`) — LEGO Bright Purple `#D3359D`, y=320
- `bin/brightness-osd` — LEGO Bright Yellow `#FAC80A`, y=430. Uses `brightnessctl` (nix), 5% steps ≤20%, 10% above.

Each popup runs `osd-click-through` after starting dzen2. The helper waits for the popup's exact `WM_NAME`, assigns resource class `osd`, raises it immediately, and assigns an empty XShape `Input` region. The class makes XMonad keep dzen OSDs above the lock screen alongside the shared-library overlays. Dimensions are recalculated from the current `Xft.dpi` whenever a popup is created (base: x=100, w=1240, h=100 at 96 DPI), so the next keypress after a monitor change uses the current display configuration. Font: JetBrainsMono Nerd Font, size 36 bold. Auto-hide after 2–3 seconds.

Audio controls and status queries have a two-second limit, followed by forced
termination after one more second if necessary. The audio scripts create or
update a popup only after the audio command succeeds. Volume reads both the
level and mute state from one mixer query; device selectors reuse each status
snapshot. A stalled audio command therefore cannot create a persistent popup
before its hide timer starts.

Regression tests: `python3 xwindow/test_osd_click_through.py` and
`bash xwindow/test_audio_osd.sh`. The shell test reproduces stalled mixer and
device queries with isolated FIFOs and checks that no overlay remains.

## Battery OSD

`bin/battery-osd.py` is a thin invocation script (argparse → call into the `osd` library), built as the `battery-osd` binary via `pkgs.writers.writePython3Bin` in `home.nix`. Warning alerts use LEGO Bright Yellow `#FAC80A`; critical alerts use LEGO Bright Red `#B40000`. Regression test: `python3 xwindow/test_battery_osd.py`.

## Zoom notification OSD

`bin/zoom-osd.py` — battery-osd-style overlay (LEGO Dark Azur `#469BC3`, centered, `height_frac 0.25`, 6 s default) whenever Zoom raises a notification. The long-lived daemon (`systemd.user.services.zoom-osd` in `gnome.nix`, same lifecycle as hangul-osd) watches two push sources:

- **Freedesktop notifications**: spawns `dbus-monitor "type='method_call',…member='Notify'"` and parses its stdout for `org.freedesktop.Notifications.Notify` calls without replacing gnome-flashback's notification daemon. `$ZOOM_OSD_APP_REGEX` (default `zoom`, case-insensitive) filters the Notify `app_name`.
- **Zoom reminder/meeting windows**: a daemon thread owns a separate X connection and watches root `SubstructureNotify` plus `PropertyNotify` on newly created children. It matches either `$ZOOM_OSD_WINDOW_REGEX` (default `zoom_linux_float_message_reminder`) or the Join-button popup signature: exact title `Zoom Workplace`, Zoom WM class, `_KDE_NET_WM_WINDOW_TYPE_OVERRIDE`, and `_NET_WM_STATE_ABOVE` or `_NET_WM_STATE_STAYS_ON_TOP`. The topmost-state requirement distinguishes the small popup from Zoom's main window, which shares the class and KDE override type. Zoom clients remain pending after their first map, so a late title, type, or state change still fires after xmonad shifts the window to a hidden workspace. Other clients stop being watched at first map. The pending-created set still suppresses xmonad `copyToAllHook` remaps on later workspace changes.
- **Display process**: each match spawns the current script in `--show` mode. Do not replace this with `os.fork()` — the X watcher makes the daemon multi-threaded, and Python 3.14's forked child can deadlock before rendering. A lock preempts the previous display process, and a daemon reaper thread waits for normal expiry so no zombie remains.
- **Why dbus-monitor, not dbus-python `BecomeMonitor`**: a dbus-python private connection granted BecomeMonitor never delivered the method-call messages to `add_message_filter` (only its own NameAcquired/NameLost signals arrived). `dbus-monitor` is the proven consumer of the monitoring interface, so the daemon parses its text output instead. Binary pinned via `$ZOOM_OSD_DBUS_MONITOR` by the `writeShellScriptBin` wrapper in `home.nix`.
- **Parser contract**: per Notify call, the first 4 `string "…"` argument lines are app_name/app_icon/summary/body; `array [` terminates the fixed args (multi-line bodies lose their tail — acceptable for a glanceable OSD).
- Test modes: `zoom-osd --show "text"` (render once and exit), `zoom-osd --render-png PATH` (offline), `notify-send --app-name=Zoom summary body` for the D-Bus path, a temporary X window titled `zoom_linux_float_message_reminder` for the legacy window path, or `python3 xwindow/test_zoom_osd.py` for matcher regression coverage.

## Hangul (Korean input) OSD

`bin/hangul-osd.py` — persistent overlay shown on every monitor while ibus-hangul is in Hangul mode. Long-lived systemd user service (`systemd.user.services.hangul-osd` in `gnome.nix`, `PartOf=graphical-session.target`). Built as a `writeShellScriptBin` wrapper that exports `GI_TYPELIB_PATH` and `HANGUL_OSD_FONT_FILE` before exec'ing the inner `writePython3Bin` impl — see `home-manager.configsymlink/AGENTS.md`.

### Mode-change source: IBus panel-private `InputMode`

Connects to the IBus private message bus from `IBus.get_address()` with `Gio.DBusConnection.new_for_address_sync`, then subscribes on `/org/freedesktop/IBus/Panel` to `com.canonical.IBus.Panel.Private.PropertyUpdated(v)` and `PropertiesRegistered(v)`. Push, no polling:

- `PropertyUpdated` carries each ibus-hangul engine-internal toggle.
- `PropertiesRegistered` carries the current state when focus enters an input context.
- The serialized `IBusProperty` named `InputMode` has state `0` / symbol `EN` for English and state `1` / symbol `한` for Hangul.

The parser recursively unwraps `GLib.Variant` containers because the two signals nest the same property at different depths. Empty property lists and malformed states are ignored. The daemon starts hidden and remains hidden until it observes state `1`; repeated reports of the same state do not recreate or tear down OSD windows.

**Why `org.gnome.Flashback.InputSources` is not the mode source**:

- Its `GetInputSources()` `icon-text` identifies the selected engine. With the `hangul` engine selected it remains `한` in both the engine's English and Hangul modes, so treating it as mode state leaves the OSD permanently visible.
- `IBus.Bus.connect("global-engine-changed", ...)` is also unsuitable: the selected engine does not change during an engine-internal Shift+Space toggle.
- The existing IBus panel already exposes the engine property updates on its private bus, so no custom `IBus.PanelService` is needed.

Implementation still requires an IBus panel implementing `com.canonical.IBus.Panel.Private`, provided by this xmonad+gnome-flashback session.

### Why a long-lived daemon, not a per-toggle script

A previous design wired Shift+Space to xmonad's keybinding map and shelled out per-press, but xmonad's grab swallows the keystroke before it reaches ibus-hangul, so Hangul mode itself stops working. The daemon observes the panel's mode-property signals instead — the user keeps using `Shift+Space` exactly as before, ibus-hangul handles the actual toggle, we just observe.

### Style

LEGO Bright Light Orange `#F8BB3D`, JejuHallasan, 60×70mm, top-right (`anchor_x=right`, `offset_x_frac=-0.015`, `anchor_y=top`, `offset_y_frac=0.02`), no outline, no shadow.

- **mm sizing** so the OSD looks the same physical size on monitors with different pixel densities (4K external + 1080p laptop). GNOME's display-scale (100% / 200%) is irrelevant: it only affects GTK applications; X windows we paint via Xlib in native pixels are unaffected.
- **No outline / no shadow** because XShape mask thresholds at `alpha_threshold=128` — drop shadows at α=0.7 (= 178) end up _inside_ the mask and render as solid coloured regions, not faded shadows. Pure-glyph look only.

### Font matching: JejuHallasan via Pango + fontconfig app-font

JejuHallasan reaches cairo through three indirections, none of which work in isolation in our session:

1. **cairo's toy font API silently falls back** when the requested family is hard to match against fontconfig's chain (this session's fontconfig prepends Noto Sans + every script-specific Noto Sans + DejaVu LGC Sans before any user family). Hangul codepoints render as `.notdef` rectangles even though `fc-match` resolves the family correctly.
2. **PangoCairo's default fontmap also fails**: it filters out fonts that don't satisfy `en` language coverage. JejuHallasan is missing 20 ASCII glyphs (`fc-validate` confirms), so it's hidden from `PangoCairo.FontMap.list_families()` and `set_family("JejuHallasan")` matches some fallback.
3. **fontconfig's app-font set bypasses the lang-coverage filter**: `FcConfigAppFontAddFile(current_config, ttf_path)` registers the font privately for our process, after which Pango's matcher sees it.

Working stack: **Pango (`use_pango=True` on the OSDStyle) + `font_file` pointing at the ttf**. The osd library's `_render_with_pango` calls `_fc_app_font_add(font_file)` once before creating the layout. ctypes calls `FcConfigAppFontAddFile` directly so we don't pull in a separate Python binding.

### Test modes

- `hangul-osd --once` — shows the OSD on every monitor unconditionally; Ctrl-C / SIGTERM to clear. (`timeout 10 hangul-osd --once` for visual sanity.)
- `hangul-osd --render-png PATH` — offline preview PNG.
- `python3 xwindow/test_hangul_osd.py` — parser and mode-transition regression tests; stubs rendering dependencies.

## Midway (invalid-session) OSD

On a workstation with `$XDG_CONFIG_HOME/midway-status/remote-label` (default `~/.config/midway-status/remote-label`), each warning displays the complete original `MW` glyph. The colour of `M` reports the workstation session and the colour of `W` reports the remote session. Red indicates an unusable session and green indicates a usable session. Magenta indicates that the checker has no previous status for that host. During an outage, `W` follows Electra’s last known Midway expiry. AEA expiry alone leaves the Midway colour unchanged. Use `midway-osd --render-png PATH --letter M` or `--letter W` to preview a warning for one host with both letters visible.

`bin/midway-osd.py` displays the persistent, click-through overlay on every monitor when either host reports an unusable Midway session (`invalid` with a non-AEA reason, `expired`, or `missing`). It hides the overlay once both sessions are usable. AEA-only failures appear in the genmon tooltip and authentication guard. An unavailable checker preserves its host’s last known status. The long-lived `systemd.user.services.midway-osd` unit has the same graphical-session lifecycle and restart policy as the other OSD daemons.

The daemon consumes `bin/midway-status` directly but filters out any `reason` beginning with `aea` (a prefix match, not a fixed set) from the visual state, so a genuine Midway failure still shows: a local cookie that is missing or expired, or a server `not authenticated`. `just mwinit` continues to treat the AEA results as invalid. It never parses the cookie or runs authentication. Cookie and status-cache directory watches re-evaluate after login, cache invalidation, or a genmon refresh. A one-shot timer fires when the Midway session expires even if no file changes, and a 60-second safety poll detects a server-side revocation when neither file changes. Its renderer follows RandR topology changes. A separate five-second display-health poll respawns an exited child while the Midway status remains invalid. The renderer is a fresh subprocess rather than an `os.fork()` child because Gio may create threads, and Python 3.14 warns that forking a multithreaded process can deadlock. Restoring the overlay after suspend or resume therefore does not require a valid-to-invalid authentication transition.

The restored Cinzel Decorative MW vector is `osd/assets/mw.svg`. The SVG renderer paints both paths at 50% alpha and uses LEGO Bright Red `#B40000` for a warning. Its 82×42 mm box sits 2 mm left of the 60×70 mm Hangul slot and is vertically centred within it. `midway-osd --once` shows it without reading credentials, `midway-osd --render-png PATH` renders an offline preview, and `python3 xwindow/test_midway_osd.py` covers status parsing, transitions, geometry, asset selection, resource identity, and offline rendering.

## Scratchpad system

- GTK can give X input focus to a child of the managed Ghostty window. The hold helper accepts focus anywhere inside that window. `python3 xwindow/test_xmonad_short_hold.py` starts the installed XMonad and real scratchpads on Xvfb. It checks that short F17 and F18 holds open fzf both when focused and after a reveal, then uses Esc to reattach to the same session. Set `XVFB` if Xvfb is outside PATH and use a Python interpreter with Xlib.
- Two independent ghostty instances (scratchpad1, scratchpad2), each running `zmx-select` with no initial query. Each window opens the same session picker and can independently attach to, create, detach from, and switch among zmx sessions.
- For an Alt hold, `openScratchpadPicker` releases its keyboard grab and focuses the slot's Ghostty. X repeat is disabled for key codes 195 and 196. `zmx-scratchpad-picker` checks focus and `_ZMX_SELECT_MODE` before sending `Ctrl+\` under an X server grab. Only a hold that began in an attachment can request a second action. Release, other key or button input, and loss of focus cancel it. The helper sends the second action to the same session's fzf Unix socket once the picker is ready. `xwindow/test_zmx_scratchpad_picker.py` exercises this with Xvfb, Python Xlib, and fzf.
- `scratchpadToggle`: per-scratchpad (left-alt → ghostty1, right-alt → ghostty2); behavior branches on whether the window is fullscreen. Fullscreen is detected from xmonad's **float map** (`W.floating` entry == `RationalRect 0 0 1 1`, what `doFullFloat` sets), **not** the `_NET_WM_STATE_FULLSCREEN` atom — exiting fullscreen runs `doSink`, which leaves that atom stale on a now-tiled window:
  - **Fullscreen** — stuck in its own workspace, never hidden: focused → `toggleWS' ["NSP"]` jumps back to the previously viewed workspace (pressing again returns, toggling between the two); parked elsewhere → jump to its workspace and focus, preserving fullscreen.
  - **Not fullscreen** (half-screen float) — classic per-window show/hide: focused → hide to NSP; visible on another screen → focus; hidden → bring to current workspace + float + focus.
- `adaptiveFloat` manage hook: landscape → side-by-side halves, portrait → stacked halves. Both orientations keep a 1% gap between scratchpads; outer margins remain unchanged.
- `refloatAdaptive`: repositions scratchpad to match current screen orientation on every show.

## Zoom notification

- `zoom_linux_float_message_reminder` — floats on all workspaces without stealing focus.
- `Zoom Workplace` Join-button popup — shifted to `8:meeting`, floated, inserted below the older client, and explicitly unfocused if its final signature arrives after ManageHook. Matching includes Zoom class plus above/stays-on-top state so the ordinary main window remains tiled.
- `annotate_toolbar` — shifted to `8:meeting` by the general zoom rule + floated via a dedicated `doFloat` rule in `meetingRules`. No `title /=?` exclusion is needed because `composeAll` stacks rules (shift + float) additively — the `zoom_linux_float_*` exclusions exist only to stop those windows from being shifted at all, which isn't what we want for the annotate bar.
- **Known bug**: with multi-monitor, moving the mouse toward the notification can trigger workspace swap (focus-follows-mouse + `copyToAll` interaction).

## Other scripts in `xwindow/bin/`

- `weather-genmon` — wttr.in JSON API pinned to Welling, London coordinates (`51.460,0.107`), which wttr.in labels as Bexley; python3 parser; 🌙 after sunset / before sunrise; tooltip: current + hourly + 3-day forecast. The tooltip uses the more specific `Welling, London` label. Hourly and daily glyphs show the forecast condition instead of an unconditional rain glyph, and rain probability has a separate text label. Used by xfce4-genmon-plugin. Regression coverage: `bash xwindow/test_weather_genmon.sh`.
- `midway-genmon` displays the Midway status in panel plugin 7 every 30 seconds. The dot is green with at least eight hours left, yellow from two to eight hours, and red below two hours or for a rejected, expired, or missing session. A magenta question mark indicates unavailable verification. The tooltip gives the Midway expiry and time remaining, plus AEA cookie and posture details. AEA-only failures use the Midway cookie's remaining time for the colour.
  - With a remote label configured, the panel shows one icon before `MW` when both Midway states and colour bands match. When they differ, a second icon appears immediately beside the first. The workstation is on the left and the remote host is on the right. The tooltip names both hosts.
  - After `jc jm`, `bin/midway-remote-status --refresh c` requests a fresh Electra report immediately, even when the next scheduled check is minutes away. Replacing the snapshot wakes the OSD. The helper then sends a refresh event to panel plugin 7. If Electra is unreachable, the display uses the last known expiry.
  - `bin/midway-remote-status --poll c` checks its schedule locally every minute. For a usable Midway session, it opens SSH at the next relevant Midway or AEA expiry, or after ten minutes, whichever comes first. A failed check or unusable Midway session schedules a retry in five minutes. While `~/.config/midway-status/one-minute-polling` exists, both checks and retries run every minute. The helper respects `XDG_CONFIG_HOME`. Removing the file restores the normal schedule on the next timer tick. Each connection requires a verified workstation Midway session. The panel and OSD read the snapshot from the user runtime directory. While a check is overdue or unavailable, the tooltip identifies estimates and gives the last report time. Electra’s Midway and AEA countdowns advance independently. An outage before the first usable report yields `unknown`. Tests are `bash xwindow/test_midway_genmon.sh`, `bash xwindow/test_midway_remote_status.sh`, and `bash bin/test_midway_status.sh`.
- `sysmon-genmon` plots CPU, MEM, IO, NET, TEMP, BAT, and DISK when free space is low in the XFCE panel. Each Braille cell holds two samples at five possible dot heights. History in `/tmp/sysmon-history` holds 30 samples, about 10 minutes at the 20-second interval. Heights `1` and `2` use green, `3` uses yellow, and `4` uses red. Battery charge uses the inverse scale. Most graphs change height at 38%, 63%, and 88%.
  - **MEM** computes used RAM by subtracting `MemAvailable` from total RAM. Yellow starts at 90% RAM use or 1% full memory stalls. Red starts at 95% RAM use or 5% full memory stalls. The graph uses the higher severity for both height and color. The tooltip reports actual RAM use, Linux memory PSI `full avg60`, and swap occupancy.
  - **NET connectivity** reads NetworkManager’s cached `CONNECTIVITY` value with a one-second timeout. For `none`, the graph marks the top and bottom dots in each sample column with `#ff79c6`. A pair of these samples renders as `⣉`. For `limited` and `portal`, the graph shows traffic and the tooltip reports the connectivity status. NetworkManager can report `limited` when its connectivity check is disabled. Old `-2` values combine several states and appear as gaps until new samples replace them. Run the regression test with `bash xwindow/test_sysmon_genmon.sh`.
  - **CPU tooltip**: package-wide average remains the panel graph because it best represents total throughput, while the tooltip adds `Peak: CPU N = X% [HIGH]` and prefixes every logical CPU at ≥80% over the full 20-second sample with `!`. This makes a sustained single-core load visible even though one saturated CPU contributes only 6.25% to the average on a 16-CPU host. The marker is diagnostic, not a thermal alarm; temperature remains the source of truth for thermal severity.
  - **TEMP** (`🌡️` sparkline + tooltip): CPU package die temp, normalized **40–100°C → 0–100%** so the height/severity quantizer paints it green ≤~77°C, yellow ~78–92°C, red ≥~92°C. Range chosen because idle is ~66°C and crit is 105°C — keeps idle green but reaches red before throttling. Sensor resolved by **driver name, not fixed `hwmonN`** (hwmon indices reshuffle across boots) via `hwmon_by_name`: `coretemp`/`temp1_input` ("Package id 0"), falling back to the `x86_pkg_temp` thermal zone, then `thinkpad`/`temp1_input`.
  - **FAN** (tooltip-only, no panel sparkline): `thinkpad`/`fan1_input` RPM. Tooltip-only because a sparkline would need an arbitrary RPM→% normalization; the raw current value is the honest, compact signal and keeps the panel narrow.
  - **DISK** (`🗄️` sparkline, shown only while red; `Disk:` tooltip line always): the smaller free space of `/` and `$HOME` from `df -Pk`. The sample is pressure on an 8 GiB scale, `100 − free_MiB·100/8192`, so red starts below about 1 GiB free (1.04 GiB, where the sample reaches 88) and yellow covers about 1–3 GiB. The history fills on every poll, so the graph that appears also shows the drop. Added after the 2026-11-01 full disk, which made programs write empty files while the panel showed nothing.
  - Both temp and fan show `n/a` in the tooltip when the sensor isn't found; temp pushes `-1` ("no data") to history so missing samples render blank, not as a false low reading.
- `battery-genmon` — standalone battery genmon (fallback; battery is also in `sysmon-genmon`).
- `random-lockscreen` — daily systemd timer; selects a lock image from
  `WALLPAPER_DIR` (default `~/Pictures/Favourites`) and writes its path to
  `${XDG_CACHE_HOME:-~/.cache}/random-lockscreen/current` for
  `lockscreen-wallpaper`. It also updates the legacy GNOME picture URI. Uses
  `script/logger/log.sh`. Actionable errors identify missing images, DBus
  failures, schema failures, and missing commands.
  - **HEIC handling**: candidates include `*.heic`; if a HEIC is picked, transcodes it to JPG (full resolution, q≈92) into `${XDG_CACHE_HOME:-~/.cache}/random-lockscreen/<basename>.<src-mtime>.jpg` and stores the cached path. Cache key includes source mtime so re-saves trigger re-conversion; older mtime variants for the same basename are removed before writing. ffmpeg over ImageMagick because Ubuntu's `convert-im6.q16` ships a buggy HEIC reader (`error/heic.c/IsHEIFSuccess/139`); ffmpeg's libavcodec unwraps the embedded HEVC/MJPEG cleanly. Conversion failure logs WARN and re-rolls.
  - **Why not skip HEIC entirely**: gnome-shell on this machine inherits `GDK_PIXBUF_MODULE_FILE` from a Nix-store `loaders.cache` (set by librsvg's home-manager wrapper) that has no HEIF loader, so a raw HEIC URI silently renders as the primary fallback colour (black) on the lock screen — converting to JPG sidesteps gdk-pixbuf's loader set entirely.
  - Test harness: `script/test_random-lockscreen.sh`.
- `on-input-change` — called by inputplug on `XISlaveAdded`; sleeps 3s for GNOME's keymap reset to settle, then re-applies `xmodmap ~/.Xmodmap`.
- `reloadmouse` — re-triggers input-remapper autoload when its device list goes stale (mouse silently reverts to right-handed). Re-execs `/usr/bin/input-remapper-control --command autoload` under `env -i` to dodge the session's leaked Nix `GI_TYPELIB_PATH`, which otherwise crashes the system CLI (`undefined symbol: g_string_copy`). See `keyd/AGENTS.md`.

## Clipboard history

`copyq` (nix) — systemd user service. xmonad Super+Shift+V runs `copyq toggle`. Super+V is universal paste (see `keyd/AGENTS.md`).

The local CopyQ automatic command `Strip Gmail Noto Emoji HTML` removes only
the `text/html` flavor from captured items containing
`fonts.gstatic.com/s/e/notoemoji/`; `text/plain` is preserved. This prevents
CopyQ's rich-content loader from repeatedly probing Gmail's remote Noto Emoji
image URLs and wedging the server.

## Monitors

Multi-monitor configurations vary by location. After monitor connection changes, `rescreenHook` with `hideNSPWorkspace` swaps NSP off visible screens. When exactly one active `eDP-*` internal output and one external output are present, Super+W targets the internal display and Super+E targets the external display by their RandR output identities; this works for horizontal and vertical arrangements. Super+Shift+W/E moves the focused window to the same physical targets. Other non-work topologies retain the leftmost/middle/rightmost mapping by screen **x-position** (`positionalScreenWorkspace`), so W→left, E→middle, R→right regardless of RandR output order or output names. This fallback remains position-based because dock output names are unstable. A DisplayLink dock names them `DVI-I-*` (evdi virtual outputs, needing DisplayLinkManager), while a DP-Alt/MST dock names them `DP-1-6-8` etc. (native GPU outputs via DisplayPort MST, no DisplayLink). Two same-vendor panels, such as dual Lenovo displays, cannot be distinguished by EDID anyway. With the laptop panel placed rightmost, R = laptop. If multiple displays are active and an external display has the two-byte EDID manufacturer ID for Dell (`DEL`) or Samsung (`SAM`), the work profile activates instead: W=Dell, E=Samsung, and R=the internal `eDP-*` laptop panel. Work targets resolve active RandR outputs to XMonad screen rectangles on each keypress instead of relying on mutable screen IDs; a disconnected work target is a no-op. DisplayLink adds a provider suffix to RandR output names (`DVI-I-1-1`) that is absent from the `/sys/class/drm` connector name (`DVI-I-1`), so EDID lookup tries both names. xfce4-panel bottom bar: 48px, using `avoidStruts`.

The inherited `gnomeConfig` Super+B binding is removed because `ToggleStruts` stores hidden gaps per workspace. Startup broadcasts `SetStruts` to every layout to clear historical hidden-gap state. This prevents a full-height tiled window from occupying the panel rectangle before `raiseFocused` places that client above neighboring windows.

After `startupHook gnomeConfig`, XMonad runs host `/usr/bin/xsetroot -cursor_name left_ptr` so empty workspace/root-window areas use the same themed Yaru cursor as applications. `gnomeConfig` otherwise leaves a small fixed-size core X cursor on the root window.

## Known issues

- **gnome-flashback "Notifications" tray icon** doesn't respond to clicks (no GNOME Shell notification panel).
