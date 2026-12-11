"""Exercise the installed XMonad Alt-hold bindings with Ghostty and zmx on Xvfb."""

import os
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from Xlib import X, XK, display
from Xlib.ext import xtest

ROOT = Path(__file__).resolve().parents[1]


class ShortHold(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory(prefix="xmonad-hold-")
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        self.addCleanup(self.stop_test_sessions)
        xvfb = os.environ.get("XVFB") or shutil.which("Xvfb")
        self.assertIsNotNone(xvfb, "set XVFB to the Xvfb executable")
        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd) as ready:
            server = subprocess.Popen([xvfb, "-displayfd", str(write_fd), "-nolisten", "tcp"],
                                      pass_fds=(write_fd,), stderr=subprocess.DEVNULL)
            self.addCleanup(server.wait)
            self.addCleanup(server.terminate)
            os.close(write_fd)
            self.screen = ":" + ready.readline().strip()
        self.assertTrue(self.screen[1:].isdigit(), "Xvfb did not allocate a display")
        self.x = display.Display(self.screen)
        self.addCleanup(self.x.close)
        self.root = self.x.screen().root
        # Exercise the keyboard mode that terminal applications can request.
        (self.home / ".zshrc").write_text("printf '\\033[>1u'\ntouch \"$HOME/shell-ready\"\n")
        (self.home / ".dotfiles").mkdir()
        (self.home / ".dotfiles/bin").symlink_to(ROOT / "bin")
        (self.home / ".config").mkdir()
        (self.home / ".config/ghostty").symlink_to(ROOT / "ghostty.configsymlink")
        startup = self.home / "bin"
        startup.mkdir()
        # Keep desktop services outside the test.
        for name in ("systemctl", "xfce4-panel", "albert", "gnome-session", "gnome-session-ctl"):
            (startup / name).symlink_to("/bin/true")
        self.marker = self.home / "fzf-ready"
        self.env = {
            "HOME": home.name, "DISPLAY": self.screen, "LANG": "C.UTF-8",
            "PATH": f"{startup}:{os.environ['PATH']}", "SHELL": "/bin/bash",
            "XDG_RUNTIME_DIR": home.name, "ZMX_DIR": str(self.home / "sessions"),
            "DBUS_SESSION_BUS_ADDRESS": "disabled:", "GDK_BACKEND": "x11",
            "GSETTINGS_BACKEND": "memory", "LIBGL_ALWAYS_SOFTWARE": "1",
            "FZF_DEFAULT_OPTS": """--bind='start:execute-silent(touch "$HOME/fzf-ready")'""",
        }
        binary = os.environ.get("TEST_XMONAD", str(Path.home() / ".xmonad/xmonad-x86_64-linux"))
        self.log = tempfile.TemporaryFile("w+")
        self.addCleanup(self.log.close)
        self.wm = subprocess.Popen([binary], env=self.env, stdout=self.log, stderr=self.log)
        self.addCleanup(self.wm.wait)
        self.addCleanup(self.wm.terminate)
        self.wait(lambda: self.prop(self.root, "_NET_SUPPORTING_WM_CHECK") is not None,
                  "XMonad did not acquire the private display")

    def stop_test_sessions(self):
        for path in (self.home / "sessions").glob("*"):
            if path.is_socket():
                subprocess.run(["zmx", "kill", path.name, "--force"], env=self.env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)

    def wait(self, check, message):
        deadline = time.monotonic() + 6
        while time.monotonic() < deadline:
            result = check()
            if result:
                return result
            time.sleep(0.01)
        self.log.seek(0)
        self.fail(f"{message}\n{self.log.read()[-3000:]}")

    def prop(self, window, name):
        value = window.get_full_property(self.x.get_atom(name), X.AnyPropertyType)
        return value.value if value else None

    def slot_window(self, slot):
        clients = self.prop(self.root, "_NET_CLIENT_LIST") or []
        for xid in clients:
            window = self.x.create_resource_object("window", xid)
            if (window.get_wm_class() or (None,))[0] == f"scratchpad{slot}":
                return window

    def active(self, window):
        return list(self.prop(self.root, "_NET_ACTIVE_WINDOW") or []) == [window.id]

    def key(self, event, code):
        xtest.fake_input(self.x, event, code)
        self.x.sync()

    def tap(self, code):
        self.key(X.KeyPress, code)
        self.key(X.KeyRelease, code)

    def exercise(self, slot, hidden):
        code, toggle = (195, 200) if slot == 1 else (196, 201)
        self.tap(toggle)
        window = self.wait(lambda: self.slot_window(slot), f"scratchpad {slot} was not managed")
        self.wait(self.marker.exists, "the initial fzf did not start")
        self.wait(lambda: self.active(window), "initial focus")
        self.marker.unlink()
        for char in "sample":
            self.tap(self.x.keysym_to_keycode(ord(char)))
        self.tap(self.x.keysym_to_keycode(XK.XK_Return))
        session_socket = self.home / "sessions/sample"
        self.wait(lambda: self.prop(window, "_ZMX_SELECT_MODE") == b"attached"
                  and session_socket.is_socket()
                  and (self.home / "shell-ready").exists(), "zmx did not attach")
        original_session = session_socket.stat()
        if hidden:
            self.tap(toggle)
            self.wait(lambda: window.get_attributes().map_state == X.IsUnmapped, "slot was not hidden")
        else:
            self.assertTrue(self.active(window))
        # keyd emits the function key 150 ms after the physical press.
        hold_seconds = 0.15 if hidden else 0.01
        start = time.monotonic()
        self.key(X.KeyPress, code)
        time.sleep(hold_seconds)
        self.key(X.KeyRelease, code)
        elapsed = time.monotonic() - start
        self.assertLess(elapsed, hold_seconds + 0.15, "test key release was delayed")
        self.wait(lambda: self.marker.exists() and self.prop(window, "_ZMX_SELECT_MODE") == b"picker",
                  f"scratchpad {slot} did not open fzf with hidden={hidden} after {elapsed:.3f}s")
        time.sleep(max(0, start + 1.3 - time.monotonic()))
        self.assertTrue(self.active(window))
        self.assertEqual(self.prop(window, "_ZMX_SELECT_MODE"), b"picker")
        self.tap(self.x.keysym_to_keycode(XK.XK_Escape))
        self.wait(lambda: self.prop(window, "_ZMX_SELECT_MODE") == b"attached"
                  and self.prop(window, "_ZMX_SESSION") == b"sample", "Esc did not reattach")
        self.assertTrue(os.path.samestat(original_session, session_socket.stat()))

    def test_left_focused(self):
        self.exercise(1, False)

    def test_left_revealed(self):
        self.exercise(1, True)

    def test_right_focused(self):
        self.exercise(2, False)

    def test_right_revealed(self):
        self.exercise(2, True)


if __name__ == "__main__":
    unittest.main()
