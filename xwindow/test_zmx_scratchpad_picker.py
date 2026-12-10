"""Exercise the Alt-hold helper on an isolated X server with a real fzf picker."""

import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

from Xlib import X, XK, Xatom, display
from Xlib.ext import xtest


HELPER = Path(__file__).parent / "bin/zmx-scratchpad-picker.py"


class ScratchpadHold(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd) as ready:
            binary = os.environ.get("XVFB") or shutil.which("Xvfb")
            cls.server = subprocess.Popen([binary, "-displayfd", str(write_fd), "-nolisten", "tcp"],
                                          pass_fds=(write_fd,))
            cls.addClassCleanup(cls.server.wait)
            cls.addClassCleanup(cls.server.terminate)
            os.close(write_fd)
            cls.screen = ":" + ready.readline().strip()

    def setUp(self):
        self.x = display.Display(self.screen)
        self.addCleanup(self.x.close)
        self.window = self.x.screen().root.create_window(0, 0, 100, 100, 0, X.CopyFromParent,
                                                         event_mask=X.KeyPressMask)
        self.window.map()
        self.window.set_input_focus(X.RevertToParent, X.CurrentTime)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "picker.sock"
        self.prop("_ZMX_SELECT_MODE", b"attached")
        self.prop("_ZMX_SESSION", b"current")
        self.prop("_ZMX_PICKER_SOCKET", os.fsencode(self.path))
        self.pressed = 195
        self.x.change_keyboard_control(key=self.pressed, auto_repeat_mode=X.AutoRepeatModeOff)
        self.key(X.KeyPress, self.pressed)
        self.addCleanup(self.key, X.KeyRelease, self.pressed)
        self.start = time.monotonic_ns()

    def prop(self, name, value):
        self.window.change_property(self.x.get_atom(name), Xatom.STRING, 8, value)
        self.x.sync()

    def key(self, kind, code):
        xtest.fake_input(self.x, kind, code)
        self.x.sync()

    def start_helper(self):
        helper = subprocess.Popen([sys.executable, HELPER, str(self.window.id), str(self.pressed), str(self.start)],
                                  env={**os.environ, "DISPLAY": self.screen})
        self.addCleanup(helper.wait)
        self.addCleanup(helper.terminate)
        return helper

    def await_shortcut(self):
        slash = self.x.keysym_to_keycode(XK.XK_backslash)
        deadline = time.monotonic() + 1
        while time.monotonic() < deadline:
            while self.x.pending_events():
                event = self.x.next_event()
                if event.type == X.KeyPress and event.detail == slash and event.state & X.ControlMask:
                    return
            select.select([self.x], [], [], max(0, deadline - time.monotonic()))
        self.fail("the initial detach shortcut did not reach the focused test window")

    def start_picker(self):
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        with os.fdopen(slave, "wb") as terminal:
            picker = subprocess.Popen(["fzf", "--no-mouse", "--print-query", "--expect=esc",
                                       f"--listen={self.path}"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                      stderr=terminal, env={**os.environ, "FZF_DEFAULT_OPTS": "",
                                                           "FZF_TTY": os.ttyname(slave), "TERM": "xterm"})
        self.addCleanup(picker.wait)
        self.addCleanup(picker.terminate)
        self.addCleanup(picker.stdout.close)
        picker.stdin.write(b"selected-row\n")
        picker.stdin.close()
        return picker

    def test_long_hold(self):
        picker = self.start_picker()
        helper = self.start_helper()
        self.await_shortcut()
        self.prop("_ZMX_SELECT_MODE", b"picker")
        self.assertEqual(helper.wait(timeout=3), 0)
        self.assertEqual(picker.wait(timeout=1), 0)
        self.assertEqual(picker.stdout.read(), b"\n\n zmx previous \nselected-row\n")
        self.assertGreaterEqual(time.monotonic_ns() - self.start, 350_000_000)
        self.assertTrue(self.x.query_keymap()[self.pressed // 8] & 1 << (self.pressed % 8))

    def test_no_previous_or_delayed_picker(self):
        for action in ("no history", "still attached", "slow picker", "still held"):
            with self.subTest(action=action):
                self.prop("_ZMX_SELECT_MODE", b"attached")
                self.prop("_ZMX_PICKER_SOCKET", b"" if action == "no history" else os.fsencode(self.path))
                picker = self.start_picker()
                self.start = time.monotonic_ns()
                helper = self.start_helper()
                self.await_shortcut()
                if action == "slow picker":
                    time.sleep(0.4)
                    self.assertIsNone(picker.poll())
                if action == "still attached":
                    time.sleep(0.4)
                    self.key(X.KeyRelease, self.pressed)
                else:
                    self.prop("_ZMX_SELECT_MODE", b"picker")
                self.assertEqual(helper.wait(timeout=1), 0)
                if action in ("slow picker", "still held"):
                    self.assertEqual(picker.wait(timeout=1), 0)
                    self.assertIn(b" zmx previous \n", picker.stdout.read())
                else:
                    self.assertIsNone(picker.poll())
                    picker.terminate()
                    picker.wait(timeout=1)
                self.key(X.KeyRelease, self.pressed)
                self.key(X.KeyPress, self.pressed)

    def test_interrupted_hold(self):
        for action in ("release", "type", "focus", "different session", "already in picker"):
            with self.subTest(action=action):
                self.prop("_ZMX_SESSION", b"current")
                self.prop("_ZMX_SELECT_MODE", b"picker" if action == "already in picker" else b"attached")
                self.window.set_input_focus(X.RevertToParent, X.CurrentTime)
                self.key(X.KeyPress, self.pressed)
                self.start = time.monotonic_ns()
                picker = self.start_picker()
                helper = self.start_helper()
                self.await_shortcut()
                self.prop("_ZMX_SELECT_MODE", b"picker")
                if action == "release":
                    self.key(X.KeyRelease, self.pressed)
                elif action == "type":
                    letter = self.x.keysym_to_keycode(XK.XK_a)
                    self.key(X.KeyPress, letter)
                    self.key(X.KeyRelease, letter)
                elif action == "focus":
                    self.x.screen().root.set_input_focus(X.RevertToParent, X.CurrentTime)
                    self.x.sync()
                elif action == "different session":
                    self.prop("_ZMX_SESSION", b"other")
                self.assertEqual(helper.wait(timeout=1), 0)
                self.assertIsNone(picker.poll())
                picker.terminate()
                picker.wait(timeout=1)
                self.key(X.KeyRelease, self.pressed)


if __name__ == "__main__":
    unittest.main()
