"""Open the zmx picker in a focused Ghostty scratchpad."""

import sys
from contextlib import closing

from Xlib import X, XK, display, error
from Xlib.ext import xtest


def property_bytes(window, name):
    atom = window.display.get_atom(name)
    value = window.get_full_property(atom, X.AnyPropertyType)
    return value.value if value is not None else None


def open_picker(connection, window):
    # Keep focus on the target for the complete XTEST sequence.
    connection.grab_server()
    try:
        if connection.get_input_focus().focus != window:
            return
        mode = property_bytes(window, "_ZMX_SELECT_MODE")
        if mode is None:
            # Older selectors identify the picker through its terminal title.
            attached = property_bytes(window, "_ZMX_SESSION")
            if not attached or property_bytes(window, "_NET_WM_NAME") == b"zmx":
                return
        elif mode != b"attached":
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
        open_picker(connection, connection.create_resource_object("window", int(sys.argv[1])))
