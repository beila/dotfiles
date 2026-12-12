"""
midway-osd — persistent, click-through MW overlay while work auth is unusable.

The daemon uses the same Midway status records as the panel. An unusable
Midway session shows the full MW symbol. Each letter shows its host's status.
AEA failures appear in the tooltip.
During an outage, the remote checker estimates expiry from the last report.
A host with unknown status keeps its previous display state.

Cookie and status-cache directory watches make authentication changes visible
immediately. A one-shot timer catches local expiry without a file change, and
a slow poll checks for server-side revocation when neither file changes.
"""

from __future__ import annotations

import argparse
import os
import signal
import subprocess
import sys
import time

from osd import (
    HANGUL_SLOT_HEIGHT_MM,
    HANGUL_SLOT_OFFSET_X_FRAC,
    HANGUL_SLOT_OFFSET_Y_FRAC,
    HANGUL_SLOT_WIDTH_MM,
    OSDStyle,
    display_on_all_monitors,
    render_surface,
    sibling_offset_mm,
)

TEXT = "MW"
RESOURCE_NAME = "midway-osd"
GAP_MM = 2.0
BOX_HEIGHT_MM = 42.0
BOX_WIDTH_MM = round(BOX_HEIGHT_MM * (939.0 / 481.0), 1)
FOREVER_SEC = 10**9
SAFETY_POLL_SEC = 60
DISPLAY_HEALTH_POLL_SEC = 5
STATE_COLORS = {"warning": "#B40000", "healthy": "#50fa7b", "unknown": "#ff79c6"}
BOTH_WARNING = ("warning", "warning")

_HANGUL_REFERENCE = OSDStyle(
    width_mm=HANGUL_SLOT_WIDTH_MM,
    height_mm=HANGUL_SLOT_HEIGHT_MM,
    anchor_x="right",
    offset_x_frac=HANGUL_SLOT_OFFSET_X_FRAC,
)


def _style_for(states: tuple[str, str]) -> OSDStyle:
    workstation, electra = states
    stylesheet = (
        f"#M {{ fill: {STATE_COLORS[workstation]}; }}\n"
        f"#W {{ fill: {STATE_COLORS[electra]}; }}"
    )
    return OSDStyle(
        fill_alpha=0.5,
        outline_rgb=None,
        shadow_rgba=None,
        image_file=os.environ.get("MIDWAY_OSD_IMAGE"),
        image_stylesheet=stylesheet.encode("ascii"),
        width_mm=BOX_WIDTH_MM,
        height_mm=BOX_HEIGHT_MM,
        anchor_x="right",
        offset_x_frac=HANGUL_SLOT_OFFSET_X_FRAC,
        offset_x_mm=sibling_offset_mm(_HANGUL_REFERENCE, GAP_MM),
        anchor_y="top",
        offset_y_frac=HANGUL_SLOT_OFFSET_Y_FRAC,
        offset_y_mm=(HANGUL_SLOT_HEIGHT_MM - BOX_HEIGHT_MM) / 2,
        per_monitor_size=True,
    )


def _status_command() -> str:
    return os.environ.get(
        "MIDWAY_STATUS_COMMAND",
        os.path.expanduser("~/.dotfiles/bin/midway-status"),
    )


def _cookie_file() -> str:
    return os.environ.get(
        "MIDWAY_COOKIE_FILE",
        os.path.expanduser("~/.midway/cookie"),
    )


def _status_cache_file() -> str:
    default_dir = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
    return os.environ.get(
        "MIDWAY_STATUS_CACHE_FILE",
        os.path.join(default_dir, f"midway-status-{os.getuid()}.cache"),
    )


def _remote_cache_file() -> str:
    return os.environ.get(
        "MIDWAY_REMOTE_STATUS_FILE",
        os.path.join(
            os.environ.get("XDG_RUNTIME_DIR") or "/tmp",
            f"midway-remote-status-{os.getuid()}.tsv",
        ),
    )


def midway_status(
    run=subprocess.run, *, remote=False,
) -> tuple[bool | None, int | None]:
    """Return (invalid, next_expiry).

    True indicates a warning. None preserves the last known state.
    The remote checker can report an estimated expiry.
    """
    command = _status_command()
    if remote:
        command = os.environ.get(
            "MIDWAY_REMOTE_STATUS_COMMAND",
            os.path.expanduser("~/.dotfiles/xwindow/bin/midway-remote-status"),
        )
    try:
        proc = run(
            [command],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
    except (OSError, ValueError) as error:
        sys.stderr.write(f"midway-osd: cannot run {command}: {error}\n")
        return None, None

    lines = proc.stdout.splitlines()
    if not lines:
        return None, None
    fields = lines[0].split("\t")
    if len(fields) < 2:
        return None, None

    state = fields[0]
    try:
        expiry = int(fields[1])
    except ValueError:
        expiry = None
    reason = fields[3] if len(fields) >= 4 else ""

    if state == "valid" and proc.returncode == 0 and expiry is not None:
        return False, expiry
    # The panel reports AEA failures separately from Midway expiry.
    if state in {"invalid", "expired", "missing"} and proc.returncode == 1:
        return not (state == "invalid" and reason.startswith("aea")), expiry
    if state == "unknown":
        return None, expiry
    return None, None


_child_process: subprocess.Popen | None = None
_child_states: tuple[str, str] | None = None


def _child_is_running() -> bool:
    global _child_process
    if _child_process is None:
        return False
    if _child_process.poll() is None:
        return True
    _child_process = None
    return False


def _display(states: tuple[str, str]) -> None:
    display_on_all_monitors(
        TEXT,
        FOREVER_SEC,
        _style_for(states),
        resource_name=RESOURCE_NAME,
        follow_monitor_changes=True,
    )


def show(states: tuple[str, str] = BOTH_WARNING) -> None:
    global _child_process, _child_states
    if _child_is_running():
        if states == _child_states:
            return
        hide()
    command = [sys.executable, os.path.abspath(__file__), "--once"]
    if states != BOTH_WARNING:
        command.extend(["--states", *states])
    _child_process = subprocess.Popen(
        command,
        stdin=subprocess.DEVNULL,
    )
    _child_states = states


def hide() -> None:
    global _child_process
    if not _child_is_running():
        return
    process = _child_process
    _child_process = None
    try:
        process.terminate()
    except ProcessLookupError:
        pass
    try:
        process.wait()
    except ChildProcessError:
        pass


class MidwayIndicator:
    """Keep each letter aligned with its host's latest status."""

    def __init__(self, show_osd=show, hide_osd=hide, *, remote_enabled=False):
        self._show = show_osd
        self._hide = hide_osd
        self._remote_enabled = remote_enabled
        self._states = ("unknown", "unknown")

    def observe(self, invalid: bool | None, remote_invalid: bool | None = None) -> None:
        if invalid is None and remote_invalid is None:
            return
        workstation, electra = self._states
        was_visible = "warning" in self._states
        if invalid is not None:
            workstation = "warning" if invalid else "healthy"
        if not self._remote_enabled:
            electra = workstation
        elif remote_invalid is not None:
            electra = "warning" if remote_invalid else "healthy"
        self._states = (workstation, electra)
        if was_visible and "warning" not in self._states:
            self._hide()
        else:
            self.ensure_display()

    def ensure_display(self) -> None:
        if "warning" in self._states:
            self._show(self._states)


def _run_daemon() -> int:
    if not os.environ.get("DISPLAY"):
        sys.stderr.write("midway-osd: $DISPLAY not set\n")
        return 1

    def cleanup(*_args):
        hide()
        sys.exit(0)

    signal.signal(signal.SIGTERM, cleanup)
    signal.signal(signal.SIGINT, cleanup)

    from gi.repository import Gio, GLib

    config_dir = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    remote_enabled = os.path.isfile(os.path.join(config_dir, "midway-status", "remote-label"))
    indicator = MidwayIndicator(remote_enabled=remote_enabled)
    expiry_source: int | None = None

    def on_expiry() -> bool:
        nonlocal expiry_source
        expiry_source = None
        evaluate()
        return False

    def evaluate() -> None:
        nonlocal expiry_source
        invalid, expiry = midway_status()
        remote_invalid, remote_expiry = midway_status(remote=True) if remote_enabled else (None, None)
        indicator.observe(invalid, remote_invalid)

        if expiry_source is not None:
            GLib.source_remove(expiry_source)
            expiry_source = None

        now = int(time.time())
        deadlines = [
            end for failed, end in ((invalid, expiry), (remote_invalid, remote_expiry))
            if failed is not True and end is not None and end > now
        ]
        if deadlines:
            expiry_source = GLib.timeout_add_seconds(min(deadlines) - now + 1, on_expiry)

    targets = {
        os.path.abspath(_cookie_file()),
        os.path.abspath(_status_cache_file()),
    }
    if remote_enabled:
        targets.add(os.path.abspath(_remote_cache_file()))
    monitors = []

    def on_directory_change(_monitor, changed, other, _event) -> None:
        changed_paths = {
            os.path.abspath(path)
            for item in (changed, other)
            if item is not None
            for path in [item.get_path()]
            if path
        }
        if targets & changed_paths:
            evaluate()

    for directory in sorted({os.path.dirname(path) or "." for path in targets}):
        try:
            monitor = Gio.File.new_for_path(directory).monitor_directory(
                Gio.FileMonitorFlags.WATCH_MOVES,
                None,
            )
            monitor.connect("changed", on_directory_change)
            monitors.append(monitor)
        except Exception as error:  # noqa: BLE001
            sys.stderr.write(
                f"midway-osd: file watch unavailable for {directory}: {error}\n"
            )

    def safety_poll() -> bool:
        evaluate()
        return True

    def display_health_poll() -> bool:
        indicator.ensure_display()
        return True

    evaluate()
    GLib.timeout_add_seconds(SAFETY_POLL_SEC, safety_poll)
    GLib.timeout_add_seconds(DISPLAY_HEALTH_POLL_SEC, display_health_poll)
    GLib.MainLoop().run()
    for monitor in monitors:
        monitor.cancel()
    return 0


def _run_once(states: tuple[str, str]) -> int:
    if not os.environ.get("DISPLAY"):
        sys.stderr.write("midway-osd: $DISPLAY not set\n")
        return 1
    _display(states)
    return 0


def _render_png(path: str, screen: str, states: tuple[str, str]) -> int:
    try:
        width, height = (int(value) for value in screen.split("x"))
    except ValueError:
        sys.stderr.write(f"midway-osd: invalid --screen: {screen}\n")
        return 2
    render_surface(
        TEXT,
        width,
        height,
        _style_for(states),
        monitor_mm=(518, 324),
    ).write_to_png(path)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        prog="midway-osd",
        description="Show a persistent warning for each unusable Midway session.",
    )
    parser.add_argument("--render-png", metavar="PATH")
    parser.add_argument("--screen", default="1920x1200", metavar="WxH")
    parser.add_argument("--once", action="store_true")
    preview = parser.add_mutually_exclusive_group()
    preview.add_argument("--letter", choices=("M", "W"), help="Show this host in warning red.")
    preview.add_argument(
        "--states", nargs=2, choices=STATE_COLORS, metavar=("WORKSTATION", "ELECTRA"),
        help="Set the two preview states (warning, healthy, or unknown).",
    )
    args = parser.parse_args()

    states = BOTH_WARNING
    if args.states:
        states = (args.states[0], args.states[1])
    elif args.letter == "M":
        states = ("warning", "healthy")
    elif args.letter == "W":
        states = ("healthy", "warning")
    if args.render_png:
        return _render_png(args.render_png, args.screen, states)
    if args.once:
        return _run_once(states)
    return _run_daemon()


if __name__ == "__main__":
    sys.exit(main())
