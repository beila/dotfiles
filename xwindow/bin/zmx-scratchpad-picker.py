"""Send the zmx session shortcut to the focused Ghostty scratchpad."""

import select
import socket
import sys
import time
from contextlib import closing

from Xlib import X, XK, display, error
from Xlib.ext import ge, xinput, xtest


def property_bytes(window, name):
    atom = window.display.get_atom(name)
    value = window.get_full_property(atom, X.AnyPropertyType)
    return value.value if value is not None else None


def send_session_shortcut(connection, window, keycode=None):
    # Keep focus on the target for the complete XTEST sequence.
    connection.grab_server()
    try:
        if connection.get_input_focus().focus != window:
            return
        mode = property_bytes(window, "_ZMX_SELECT_MODE")
        if mode not in (None, b"picker", b"attached"):
            return
        # The initial picker has no session to recall. Older selectors publish only the session name.
        if mode != b"attached" and not property_bytes(window, "_ZMX_SESSION"):
            return
        ctrl = connection.keysym_to_keycode(XK.XK_Control_L)
        slash = connection.keysym_to_keycode(XK.XK_backslash)
        for event, code in ((X.KeyPress, ctrl), (X.KeyPress, slash),
                            (X.KeyRelease, slash), (X.KeyRelease, ctrl)):
            xtest.fake_input(connection, event, code)
        if mode == b"attached" and keycode and key_is_down(connection, keycode):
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


def recall_previous(connection, window, session, keycode, deadline):
    # A busy selector can take longer than the hold threshold to start fzf.
    while time.monotonic() < deadline + 2:
        remaining = max(0, deadline - time.monotonic())
        select.select([connection], [], [], remaining)
        connection.grab_server()
        try:
            if connection.get_input_focus().focus != window or not key_is_down(connection, keycode):
                return
            if interrupted(connection) or property_bytes(window, "_ZMX_SESSION") != session:
                return
            if time.monotonic() < deadline:
                continue
            if property_bytes(window, "_ZMX_SELECT_MODE") == b"picker":
                path = property_bytes(window, "_ZMX_PICKER_SOCKET")
                if not path:
                    return
                with socket.socket(socket.AF_UNIX) as client:
                    client.settimeout(0.05)
                    try:
                        client.connect(path)
                    except (FileNotFoundError, ConnectionRefusedError):
                        pass
                    else:
                        body = b"print( zmx previous )+accept"
                        request = b"POST / HTTP/1.0\r\nHost: localhost\r\nContent-Length: %d\r\n\r\n%s"
                        client.sendall(request % (len(body), body))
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
            recall_previous(connection, window, session, keycode, int(sys.argv[3]) / 1e9 + 0.35)
