"""Send the zmx session shortcut to the focused Ghostty scratchpad."""

import os
import select
import socket
import sys
import termios
import time
from contextlib import closing
from pathlib import Path

from Xlib import X, XK, display, error
from Xlib.ext import ge, xinput, xtest

# keyd sends the hold key 150 ms after the physical press.
RECALL_DELAY_AFTER_KEYD = 1.05


def property_bytes(window, name):
    atom = window.display.get_atom(name)
    value = window.get_full_property(atom, X.AnyPropertyType)
    return value.value if value is not None else None


def scratchpad_has_focus(connection, window):
    # GTK can give keyboard focus to a child of the managed Ghostty window.
    focus = connection.get_input_focus().focus
    while focus not in (X.NONE, X.PointerRoot):
        if focus == window:
            return True
        focus = focus.query_tree().parent
    return False


def children(process):
    for child_file in (process / "task").glob("*/children"):
        try:
            yield from (Path("/proc") / pid for pid in child_file.read_text().split())
        except OSError:
            continue


def nul_fields(path):
    try:
        return path.read_bytes().rstrip(b"\0").split(b"\0")
    except OSError:
        return []


def window_selector(window):
    owner = property_bytes(window, "_NET_WM_PID")
    if owner is None:
        return None
    window_id = b"WINDOWID=%d" % window.id
    for child in children(Path("/proc") / str(owner[0])):
        argv = nul_fields(child / "cmdline")
        if len(argv) >= 2 and os.path.basename(argv[1]) == b"zmx-select" and window_id in nul_fields(child / "environ"):
            return child
    return None


def legacy_picker_ready(selector):
    # The selector runs fzf in a Bash command substitution. Its preview uses a separate process.
    for subshell in children(selector):
        for job in children(subshell):
            argv = nul_fields(job / "cmdline")
            if not argv or os.path.basename(argv[0]) != b"fzf" or b"--prompt=zmx> " not in argv:
                continue
            bindings = (arg.removeprefix(b"--expect=").split(b",") for arg in argv if arg.startswith(b"--expect="))
            if not any(b"ctrl-\\" in keys for keys in bindings):
                continue
            # Before fzf sets raw mode, the terminal can interpret Ctrl+backslash as SIGQUIT.
            try:
                fd = os.open(job / "fd/2", os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
                with os.fdopen(fd, "rb", buffering=0) as terminal:
                    return not termios.tcgetattr(terminal)[3] & (termios.ICANON | termios.ISIG)
            except (OSError, termios.error):
                continue
    return False


def send_ctrl_backslash(connection):
    ctrl = connection.keysym_to_keycode(XK.XK_Control_L)
    slash = connection.keysym_to_keycode(XK.XK_backslash)
    for event, code in ((X.KeyPress, ctrl), (X.KeyPress, slash),
                        (X.KeyRelease, slash), (X.KeyRelease, ctrl)):
        xtest.fake_input(connection, event, code)


def send_session_shortcut(connection, window, keycode=None):
    # Keep focus on the target for the complete XTEST sequence.
    connection.grab_server()
    try:
        if not scratchpad_has_focus(connection, window):
            return
        mode = property_bytes(window, "_ZMX_SELECT_MODE")
        if mode not in (None, b"picker", b"attached"):
            return
        # The initial picker has no session to recall. Older selectors publish only the session name.
        if mode != b"attached" and not property_bytes(window, "_ZMX_SESSION"):
            return
        attached = mode == b"attached"
        if mode is None:
            selector = window_selector(window)
            jobs = (nul_fields(job / "cmdline") for job in children(selector)) if selector else ()
            attached = any(len(argv) >= 2 and os.path.basename(argv[0]) == b"zmx" and argv[1] == b"attach" for argv in jobs)
        send_ctrl_backslash(connection)
        if attached and keycode and key_is_down(connection, keycode):
            # Stop on the first input after our detach shortcut, including release of the hold key.
            connection.xinput_query_version()
            mask = xinput.RawKeyPressMask | xinput.RawKeyReleaseMask | xinput.RawButtonPressMask | xinput.RawButtonReleaseMask
            connection.screen().root.xinput_select_events([(xinput.AllMasterDevices, mask)])
            window.change_attributes(event_mask=X.FocusChangeMask)
            return property_bytes(window, "_ZMX_SESSION")
    except error.BadWindow:
        pass
    finally:
        connection.ungrab_server()
        connection.sync()


def key_is_down(connection, keycode):
    return connection.query_keymap()[keycode // 8] & (1 << (keycode % 8))


def interrupted(connection):
    while connection.pending_events():
        event = connection.next_event()
        if event.type in (X.FocusOut, ge.GenericEventCode):
            return True
    return False


def request_previous(path):
    body = b"print( zmx previous )+accept"
    request = b"POST / HTTP/1.0\r\nHost: localhost\r\nContent-Length: %d\r\n\r\n%s"
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(0.05)
        try:
            client.connect(path)
        except (FileNotFoundError, ConnectionRefusedError):
            return False
        client.sendall(request % (len(body), body))
        return True


def recall_previous(connection, window, session, keycode, deadline):
    # A busy selector can take longer than the hold threshold to start fzf.
    selector = None
    while time.monotonic() < deadline + 2:
        remaining = max(0, deadline - time.monotonic())
        select.select([connection], [], [], remaining)
        connection.grab_server()
        try:
            if not scratchpad_has_focus(connection, window) or not key_is_down(connection, keycode):
                return
            if interrupted(connection) or property_bytes(window, "_ZMX_SESSION") != session:
                return
            if time.monotonic() < deadline:
                continue
            mode = property_bytes(window, "_ZMX_SELECT_MODE")
            if mode == b"picker" or mode is None:
                path = property_bytes(window, "_ZMX_PICKER_SOCKET")
                if path:
                    if request_previous(path):
                        return
                else:
                    selector = selector or window_selector(window)
                    if selector is None:
                        return
                    if legacy_picker_ready(selector):
                        send_ctrl_backslash(connection)
                        return
        except (error.BadWindow, OSError):
            return
        finally:
            connection.ungrab_server()
            connection.sync()
        select.select([connection], [], [], 0.02)


if __name__ == "__main__":
    with closing(display.Display()) as connection:
        window = connection.create_resource_object("window", int(sys.argv[1]))
        keycode = int(sys.argv[2]) if len(sys.argv) == 4 else None
        session = send_session_shortcut(connection, window, keycode)
        if session:
            recall_previous(connection, window, session, keycode, int(sys.argv[3]) / 1e9 + RECALL_DELAY_AFTER_KEYD)
