"""Exercise the Alt-hold helper on an isolated X server with a real fzf picker."""

import os
import pty
import select
import shlex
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
SELECTOR = Path(os.environ.get("TEST_ZMX_SELECTOR", Path(__file__).resolve().parents[1] / "bin/zmx-select"))


class PrivateDisplay(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd) as ready:
            binary = os.environ.get("XVFB") or shutil.which("Xvfb")
            cls.server = subprocess.Popen([binary, "-displayfd", str(write_fd), "-noreset", "-nolisten", "tcp"],
                                          pass_fds=(write_fd,))
            cls.addClassCleanup(cls.server.wait)
            cls.addClassCleanup(cls.server.terminate)
            os.close(write_fd)
            cls.screen = ":" + ready.readline().strip()


class ScratchpadHold(PrivateDisplay):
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
        self.assertGreaterEqual(time.monotonic_ns() - self.start, 1_050_000_000)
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
                    time.sleep(1.1)
                    self.assertIsNone(picker.poll())
                if action == "still attached":
                    time.sleep(0.4)
                    self.key(X.KeyRelease, self.pressed)
                else:
                    self.prop("_ZMX_SELECT_MODE", b"picker")
                self.assertEqual(helper.wait(timeout=2), 0)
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
                    time.sleep(0.65)
                    self.assertIsNone(picker.poll(), "a medium hold must leave the picker open")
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
                self.assertEqual(helper.wait(timeout=2), 0)
                self.assertIsNone(picker.poll())
                picker.terminate()
                picker.wait(timeout=1)
                self.key(X.KeyRelease, self.pressed)


class ProductionSelector(PrivateDisplay):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(build.cleanup)
        cls.wm = Path(build.name) / "xmonad-x86_64-linux"
        ghc = os.environ.get("XMONAD_GHC") or subprocess.check_output(
            ["sed", "-n", "s/^export XMONAD_GHC='\\(.*\\)'/\\1/p", shutil.which("xmonad")], text=True).strip() or "ghc"
        subprocess.run([ghc, "--make", "xmonad.hs", "test/XMonadDockConfig.hs", "-ilib", "-v0",
                        "-main-is", "XMonadDockConfig.main", "-outputdir", build.name, "-o", cls.wm],
                       cwd=HELPER.resolve().parents[1] / "xmonad.symlink", check=True)

    def start_selector(self, hidden_properties=(), slot="scratchpad2"):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.env = {
            "PATH": temp.name + os.pathsep + os.environ["PATH"], "HOME": temp.name, "DISPLAY": self.screen,
            "XDG_RUNTIME_DIR": temp.name, "ZMX_DIR": temp.name + "/sessions",
            "XDG_CONFIG_HOME": temp.name, "XDG_CACHE_HOME": temp.name,
            "ZDOTDIR": temp.name, "SHELL": "/bin/bash", "LANG": "C.UTF-8",
            "DBUS_SESSION_BUS_ADDRESS": "disabled:", "GDK_BACKEND": "x11",
            "LIBGL_ALWAYS_SOFTWARE": "1", "GSETTINGS_BACKEND": "memory",
            "FZF_DEFAULT_OPTS": """--bind='start:execute-silent(touch "$XDG_RUNTIME_DIR/ready")'""",
        }
        helper = Path(temp.name) / "zmx-scratchpad-picker"
        helper.write_text("#!/bin/sh\nexec " + shlex.join([sys.executable, str(HELPER.resolve())]) + ' "$@"\n')
        helper.chmod(0o700)
        history = Path(temp.name) / ".local/state/zmx/history"
        history.mkdir(parents=True)
        for i in range(45):
            (history / f"saved-{i}.name").write_text(f"saved-{i}\n")
            (history / f"saved-{i}.cwd").write_text("/tmp\n")
        if hidden_properties:
            xprop = Path(temp.name) / "xprop"
            xprop.write_text('#!/bin/sh\ncase "$4" in ' + "|".join(hidden_properties) +
                             ") exit 0 ;; esac\nexec " + shlex.quote(shutil.which("xprop")) + ' "$@"\n')
            xprop.chmod(0o700)
        self.x = display.Display(self.screen)
        self.addCleanup(self.x.close)
        self.root = self.x.screen().root
        wm = subprocess.Popen([self.wm], env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(wm.wait)
        self.addCleanup(wm.terminate)
        self.wait_for(lambda: self.root.get_attributes().all_event_masks & X.SubstructureRedirectMask,
                      "XMonad did not acquire the private display")
        self.terminal = subprocess.Popen(
            ["ghostty", "--config-default-files=false", "--gtk-single-instance=false",
             "--x11-instance-name=" + slot, "--shell-integration=none",
             "-e", str(SELECTOR), "first"], env=self.env, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL)
        self.addCleanup(self.stop_terminal)
        windows = subprocess.check_output(["xdotool", "search", "--onlyvisible", "--sync", "--classname", "^" + slot + "$"],
                                          env=self.env, timeout=6)
        self.window = self.x.create_resource_object("window", int(windows.splitlines()[0]))
        self.wait_for((Path(temp.name) / "ready").is_file, "fzf did not start")

    def stop_terminal(self):
        self.terminal.terminate()
        self.terminal.wait(timeout=5)
        for path in Path(self.env["ZMX_DIR"]).glob("*"):
            if path.is_socket():
                subprocess.run(["zmx", "kill", path.name, "--force"], env=self.env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)

    def wait_for(self, check, message, timeout=4):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            result = check()
            if result:
                return result
            time.sleep(0.01)
        if hasattr(self, "window"):
            state = [self.prop(self.window, key) for key in ("_ZMX_SELECT_MODE", "_ZMX_SESSION", "_NET_WM_NAME")]
            clients = subprocess.run(["zmx", "list"], env=self.env, capture_output=True, timeout=1)
            self.fail(f"{message} (properties {state}, sessions {clients.stdout!r})")
        self.fail(message)

    def prop(self, window, name):
        prop = window.get_full_property(self.x.get_atom(name), X.AnyPropertyType)
        return prop.value if prop else None

    def press(self, keysym, control=False):
        code = self.x.keysym_to_keycode(keysym)
        ctrl = self.x.keysym_to_keycode(XK.XK_Control_L)
        if control:
            xtest.fake_input(self.x, X.KeyPress, ctrl)
        xtest.fake_input(self.x, X.KeyPress, code)
        xtest.fake_input(self.x, X.KeyRelease, code)
        if control:
            xtest.fake_input(self.x, X.KeyRelease, ctrl)
        self.x.sync()

    def await_attachment(self, name):
        def attached():
            if self.prop(self.window, "_ZMX_SESSION") != name or self.prop(self.window, "_NET_WM_NAME") == b"zmx":
                return False
            sessions = subprocess.check_output(["zmx", "list"], env=self.env, timeout=1)
            for row in sessions.splitlines():
                fields = dict(field.split(b"=", 1) for field in row.lstrip().split(b"\t") if b"=" in field)
                if fields.get(b"name") == name:
                    return int(fields.get(b"clients", 0)) > 0
            return False

        self.wait_for(attached, f"the picker did not attach to {name!r}")

    def hold_from_attachment(self, code, expected):
        self.x.change_keyboard_control(key=code, auto_repeat_mode=X.AutoRepeatModeOff)
        self.x.sync()
        started = time.monotonic()
        xtest.fake_input(self.x, X.KeyPress, code)
        self.x.sync()
        try:
            self.wait_for(lambda: self.prop(self.window, "_NET_WM_NAME") == b"zmx",
                          "the first shortcut did not open the picker")
            self.await_attachment(expected)
            self.assertGreaterEqual(time.monotonic() - started, 1.05)
        finally:
            xtest.fake_input(self.x, X.KeyRelease, code)
            self.x.sync()

    def test_first_attachment(self):
        self.start_selector(slot="scratchpad1")
        self.press(XK.XK_Return)
        self.await_attachment(b"first")
        self.hold_from_attachment(195, b"first")

    def test_switch_between_attachments(self):
        self.start_selector()
        self.switch_between_attachments()

    def test_selector_without_socket_property(self):
        self.start_selector(("_ZMX_PICKER_SOCKET",))
        self.switch_between_attachments()

    def test_selector_without_mode_or_socket_properties(self):
        self.start_selector(("_ZMX_SELECT_MODE", "_ZMX_PICKER_SOCKET"))
        self.switch_between_attachments()

    def switch_between_attachments(self):
        self.press(XK.XK_Return)
        self.await_attachment(b"first")
        ready = Path(self.env["XDG_RUNTIME_DIR"]) / "ready"
        ready.unlink()
        self.press(XK.XK_backslash, control=True)
        self.wait_for(ready.is_file, "fzf did not return after detach")
        for letter in "second":
            self.press(ord(letter))
        self.press(XK.XK_n, control=True)
        self.await_attachment(b"second")
        self.hold_from_attachment(196, b"first")
        self.hold_from_attachment(196, b"second")


if __name__ == "__main__":
    unittest.main()
