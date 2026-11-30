"""Send the zmx session shortcut to the focused Ghostty scratchpad."""

import sys
from contextlib import closing

from Xlib import X, XK, display, error
from Xlib.ext import xtest


def property_bytes(window, name):
    atom = window.display.get_atom(name)
    value = window.get_full_property(atom, X.AnyPropertyType)
    return value.value if value is not None else None


def send_session_shortcut(connection, window):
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
    except error.BadWindow:
        pass
    finally:
        connection.ungrab_server()
        connection.sync()


if __name__ == "__main__":
    with closing(display.Display()) as connection:
        send_session_shortcut(connection, connection.create_resource_object("window", int(sys.argv[1])))
