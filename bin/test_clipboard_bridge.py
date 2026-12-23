#!/usr/bin/env python3
"""Exercise clipboard transport with an isolated native clipboard."""

import hashlib
import os
import pty
import select
import shlex
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent.parent
BRIDGE = ROOT / "bin/clipboard-bridge"
sys.path.insert(0, str(ROOT / "bin"))

from clipboard_bridge import forward_route, request_operation, tui_socket
from clipboard_tui import BRACKET_END, BRACKET_START, COPY_KEY, COPY_SHORTCUTS, Input

PNG = (
    b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
    b"\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
    b"\x00\x00\x00\x0bIDATx\x9cc`\x00\x02\x00\x00\x05\x00\x01\xa5\xf6E@"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class ClipboardBridgeTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="clipboard-test-")
        self.directory = Path(self.temp.name)
        self.addCleanup(self.temp.cleanup)
        self.clipboard = self.directory / "clipboard"
        self.clipboard.write_bytes(b"")
        binaries = self.directory / "bin"
        binaries.mkdir()
        xclip = binaries / "xclip"
        xclip.write_text(
            '#!/bin/sh\n'
            'if [ "$TEST_NATIVE_FAILURE" = 1 ]; then exit 7; fi\n'
            'case "$*" in\n'
            '  *-out*) cat "$TEST_CLIPBOARD" ;;\n'
            '  *) cat > "$TEST_CLIPBOARD" ;;\n'
            'esac\n'
        )
        xclip.chmod(0o755)
        self.opened_url = self.directory / "opened-url"
        gio = binaries / "gio"
        gio.write_text(
            '#!/bin/sh\n'
            '[ "$#" = 2 ] && [ "$1" = open ] || exit 2\n'
            'printf %s "$2" > "$TEST_OPENED_URL"\n'
        )
        gio.chmod(0o755)
        self.env = {
            **os.environ,
            "SHELL": "/bin/sh",
            "PATH": f"{binaries}:{os.environ['PATH']}",
            "TEST_BIN": str(binaries),
            "DISPLAY": ":clipboard-test",
            "TEST_CLIPBOARD": str(self.clipboard),
            "TEST_OPENED_URL": str(self.opened_url),
        }
        for key in ("WAYLAND_DISPLAY", "SSH_CONNECTION", "SSH_TTY", "ZMX_SESSION",
                    "BROWSER", "CLIPBOARD_NATIVE_PATH"):
            self.env.pop(key, None)
        self.session = f"test-{os.getpid()}-{self.directory.name}"
        self.remote_env = {
            **self.env,
            "SSH_CONNECTION": "test",
            "ZMX_SESSION": self.session,
        }
        self.path = Path(self.run_bridge("prepare", self.session).stdout.decode().strip())
        self.addCleanup(self.path.unlink, missing_ok=True)

    def run_bridge(self, *args, env=None, data=None, check=True):
        return subprocess.run(
            [str(BRIDGE), *args],
            input=data,
            env=env or self.env,
            capture_output=True,
            timeout=15,
            check=check,
        )

    def serve(self, env=None, *args):
        process = subprocess.Popen(
            [str(BRIDGE), "serve", str(self.path), *args],
            env=env or self.env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )

        def stop():
            if process.poll() is None:
                process.terminate()
            process.communicate(timeout=5)

        self.addCleanup(stop)
        for _ in range(100):
            if self.path.exists():
                return process
            if process.poll() is not None:
                self.fail(process.communicate()[1].decode())
            time.sleep(0.01)
        self.fail("clipboard server did not start")

    def test_preview_forwards(self):
        preview = ROOT / "bin/jc-preview"
        calls = self.directory / "ssh-calls"
        ssh = self.directory / "bin/ssh"
        ssh.write_text('#!/bin/sh\nprintf "%s\\n" "$@" >> "$TEST_SSH_CALLS"\n')
        ssh.chmod(0o755)
        control = str(self.directory / "master")
        self.serve({**self.env, "TEST_SSH_CALLS": str(calls)}, "--ssh-control", control)

        def run(*args):
            return subprocess.check_output([preview, *args], env=self.remote_env, text=True).strip()

        default = int(run("port"))
        self.assertTrue(20000 <= default < 32000)
        url = run()
        self.assertEqual(url, run(str(default)))
        self.assertEqual(run("6000"), run("6000"))
        self.assertEqual(calls.read_text().splitlines().count("forward"), 2)
        with socket.socket() as busy:
            busy.bind(("127.0.0.1", 0))
            remote = busy.getsockname()[1]
            local = urlsplit(run(str(remote))).port
            self.assertNotEqual(local, remote)
        args = calls.read_text().splitlines()
        self.assertEqual(args[-9:], [
            "-F", "/dev/null", "-S", control, "-O", "forward",
            "-L", f"127.0.0.1:{local}:127.0.0.1:{remote}", "localhost",
        ])
        self.assertTrue(all(int(spec.split(":")[1]) >= 20000 for spec in args if spec.startswith("127.0.0.1:")))
        for invalid in (b"0", b"65536", b"127.0.0.2:8080", b"-Oexit", b"8000\n"):
            with self.subTest(invalid=invalid):
                with self.assertRaisesRegex(RuntimeError, "remote TCP port"):
                    request_operation(self.path, b"F", invalid)
        self.assertEqual(calls.read_text().splitlines(), args)

    def test_preview_requires_a_live_ssh_master(self):
        self.serve(self.env, "--ssh-control", str(self.directory / "missing"))
        with self.assertRaisesRegex(RuntimeError, "Control socket"):
            request_operation(self.path, b"F", b"5173")
        self.run_bridge("copy", env=self.remote_env, data=b"still available")
        self.assertEqual(self.clipboard.read_bytes(), b"still available")

    @unittest.skipUnless(hasattr(os, "pidfd_open"), "requires Linux process descriptors")
    def test_shell_owned_preview_survives_disconnect(self):
        from jc_preview import persistent_forward, process_stat

        ready = self.directory / "online"
        ssh = self.directory / "bin/ssh"
        ssh.write_text('#!/bin/sh\ntest -e "$TEST_ONLINE" || exit 255\nexec cat\n')
        ssh.chmod(0o755)

        def echo(port):
            with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
                client.sendall(b"preview")
                client.shutdown(socket.SHUT_WR)
                return client.makefile("rb").read()

        with subprocess.Popen(["sleep", "30"]) as shell, socket.socket() as busy:
            try:
                busy.bind(("127.0.0.1", 0))
                remote = busy.getsockname()[1]
                owner = shell.pid, process_stat(shell.pid)[1]
                with patch.dict(os.environ, {**self.env, "TEST_ONLINE": str(ready)}):
                    port = persistent_forward("preview-test", owner, remote)
                    self.assertNotEqual(port, remote)
                    ready.touch()
                    self.assertEqual(echo(port), b"preview")
                    ready.unlink()
                    try:
                        self.assertEqual(echo(port), b"")
                    except ConnectionResetError:
                        pass
                    busy.close()
                    self.assertEqual(persistent_forward("preview-test", owner, remote), port)
                    ready.touch()
                    self.assertEqual(echo(port), b"preview")
            finally:
                shell.terminate()
        for _ in range(100):
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=1):
                    time.sleep(0.02)
            except ConnectionRefusedError:
                break
        else:
            self.fail("preview listener survived the local shell")

    def test_native_and_remote_bytes(self):
        text = "한글 and spaces\nsecond line\n\n".encode()
        self.run_bridge("copy", data=text)
        self.assertEqual(self.run_bridge("paste").stdout, text)
        self.serve()
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(self.path.parent.stat().st_mode), 0o700)
        self.run_bridge("copy", env=self.remote_env, data=text)
        self.assertEqual(self.clipboard.read_bytes(), text)
        self.clipboard.write_bytes(b"new local content\n")
        self.assertEqual(
            self.run_bridge("paste", env=self.remote_env).stdout, b"new local content\n"
        )
        self.run_bridge("copy", env=self.remote_env, data=b"")
        self.assertEqual(self.clipboard.read_bytes(), b"")

    def test_shell_commands_and_files(self):
        self.serve()
        source = self.directory / "space in filename"
        source.write_bytes(b"file\n")
        env = {**self.remote_env, "DOTFILES_ROOT": str(ROOT)}
        result = subprocess.run(
            [
                "zsh", "-f", "-c",
                ('fpath=("$DOTFILES_ROOT/zsh/functions" $fpath); '
                 'autoload -Uz c p; c "$1" -; p'),
                "test", str(source),
            ],
            input=b"stdin\n",
            env=env,
            capture_output=True,
            timeout=15,
            check=True,
        )
        self.assertEqual(result.stdout, b"file\nstdin\n")

    def test_reconnect_reuses_session_path(self):
        first = self.serve()
        first.terminate()
        first.wait(timeout=5)
        self.run_bridge("prepare", self.session)
        self.serve()
        self.run_bridge("copy", env=self.remote_env, data=b"reconnected")
        self.assertEqual(self.clipboard.read_bytes(), b"reconnected")
        other = {**self.remote_env, "ZMX_SESSION": self.session + "-other"}
        self.assertNotEqual(self.run_bridge("paste", env=other, check=False).returncode, 0)

    def test_disconnected_and_native_failures(self):
        failure = self.run_bridge("copy", env=self.remote_env, data=b"lost", check=False)
        self.assertNotEqual(failure.returncode, 0)
        self.assertIn(b"reconnect with jc", failure.stderr)
        self.assertEqual(self.clipboard.read_bytes(), b"")
        self.serve({**self.env, "TEST_NATIVE_FAILURE": "1"})
        failure = self.run_bridge("paste", env=self.remote_env, check=False)
        self.assertNotEqual(failure.returncode, 0)
        self.assertIn(b"exit status 7", failure.stderr)

    def test_codex_browser_uses_attached_workstation(self):
        self.serve()
        codex = self.directory / "bin/codex"
        codex.write_text(
            '#!/bin/sh\n'
            'printf "BROWSER=<%s>\\n" "$BROWSER"\n'
            'while [ "$1" = -c ]; do shift 2; done\n'
            'if [ "$BROWSER" = workstation-browser ]; then exec "$BROWSER" "$1"; fi\n'
        )
        codex.chmod(0o755)
        (codex.parent / "claude").symlink_to(codex)
        url = "https://example.org/path?q=a%20b&view=(all)#history"
        for command, env, expected in (
            ("codex", self.remote_env, "workstation-browser"),
            ("codex", {**self.env, "ZMX_SESSION": self.session + "-local"}, ""),
            ("codex", {**self.remote_env, "BROWSER": "custom-browser"}, "custom-browser"),
            ("claude", self.remote_env, ""),
        ):
            with self.subTest(command=command, expected=expected):
                self.opened_url.unlink(missing_ok=True)
                shell = (
                    'fpath=("$DOTFILES_ROOT/zsh/functions" $fpath); '
                    '[[ ${commands[$1]} == "$TEST_BIN/$1" ]] || exit 1; '
                    'autoload -Uz "$1"; "$1" "$2"'
                )
                invocation = shlex.join(["zsh", "-fc", shell, "test", command, url])
                result = subprocess.run(
                    ["script", "-qec", invocation, "/dev/null"],
                    env={**env, "DOTFILES_ROOT": str(ROOT)}, stdin=subprocess.DEVNULL,
                    capture_output=True, timeout=10, check=True,
                )
                self.assertIn(f"BROWSER=<{expected}>".encode(), result.stdout)
                if expected == "workstation-browser":
                    self.assertEqual(self.opened_url.read_text(), url)
                else:
                    self.assertFalse(self.opened_url.exists())

    def test_codex_launch_defaults(self):
        codex = self.directory / "bin/codex"
        codex.write_text('#!/bin/sh\nfor arg do printf "%s\\0" "$arg"; done > "$CAPTURE"\n')
        codex.chmod(0o755)
        capture = self.directory / "args"
        shell = (
            'fpath=("$DOTFILES_ROOT/zsh/functions" $fpath); '
            '[[ ${commands[codex]} == "$TEST_BIN/codex" ]] || exit 1; '
            'autoload -Uz codex; codex "$@"'
        )
        defaults = ["-c", "service_tier=ultrafast"]
        for args, tty, nested, expected in (
            ([], True, False, defaults),
            (["--cd", "exec", "two words"], True, False, defaults),
            (["--", "review"], True, False, defaults),
            (["agents"], True, False, defaults),
            (["resume", "exec"], True, False, defaults),
            (["fork", "--last"], True, False, defaults),
            (["-c", "service_tier=default"], True, False, defaults),
            (["--profile", "work"], True, False, []),
            (["--cd", "/tmp", "exec", "two words"], True, False, []),
            (["-c", "model=x", "review"], True, False, []),
            (["debug", "models"], True, False, []),
            (["exec", "resume"], True, False, []),
            ([], False, False, []),
            ([], True, True, []),
        ):
            with self.subTest(args=args, tty=tty, nested=nested):
                argv = ["zsh", "-fc", shell, "test", *args]
                if tty:
                    argv = ["script", "-qec", shlex.join(argv), "/dev/null"]
                env = {**self.env, "DOTFILES_ROOT": str(ROOT), "CAPTURE": str(capture),
                       "CODEX_THREAD_ID": "worker" if nested else ""}
                subprocess.run(argv, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                               timeout=10, check=True)
                self.assertEqual(capture.read_bytes(),
                                 b"".join(os.fsencode(arg) + b"\0" for arg in [*expected, *args]))

    def test_workstation_rejects_invalid_web_links(self):
        self.serve()
        for url in (b"file:///etc/hosts", b"javascript:alert(1)", b"--help", b"https:///path",
                    b"https://example.org/\n", b"https://[bad", b"\xff"):
            with self.subTest(url=url), self.assertRaises(RuntimeError):
                request_operation(self.path, b"O", url)
        self.assertFalse(self.opened_url.exists())
        self.assertEqual(request_operation(self.path, b"O", b"http://example.org/path"), b"")
        self.assertEqual(self.opened_url.read_bytes(), b"http://example.org/path")

    def test_image_transport_and_scoped_providers(self):
        self.clipboard.write_bytes(PNG)
        self.assertEqual(self.run_bridge("paste", "--image").stdout, PNG)
        self.serve()
        self.assertEqual(self.run_bridge("paste", "--image", env=self.remote_env).stdout, PNG)
        self.assertEqual(
            self.run_bridge("provider", "xclip", "-o", "-t", "image/png", env=self.remote_env).stdout,
            PNG,
        )
        self.run_bridge("provider", "xclip", "-selection", "clipboard",
                        data=b"copied from a TUI", env=self.remote_env)
        self.assertEqual(self.clipboard.read_bytes(), b"copied from a TUI")
        self.assertNotEqual(self.run_bridge("paste", "--image", check=False).returncode, 0)

    def test_paste_parser_preserves_split_bracketed_text(self):
        calls = []
        parser = Input(lambda: calls.append(True) or b"IMAGE", alt_v=True)
        packet = BRACKET_START + b"literal \x16 and \x1bv" + BRACKET_END
        output = b"".join(parser.feed(bytes([byte])) for byte in packet)
        self.assertEqual(output, packet)
        self.assertEqual(calls, [])
        for shortcut in (b"\x16", b"\x1bv", b"\x1b[118;5u"):
            output = b"".join(parser.feed(bytes([byte])) for byte in shortcut)
            self.assertEqual(output, b"IMAGE")
        self.assertEqual(len(calls), 3)
        for shortcut in COPY_SHORTCUTS:
            output = b"".join(parser.feed(bytes([byte])) for byte in shortcut)
            self.assertEqual(output, COPY_KEY)

    def test_remote_tui_pty_image_and_window_route(self):
        self.serve()
        self.clipboard.write_bytes(PNG)
        master, slave = pty.openpty()
        child_code = (
            "import os, tty\n"
            "tty.setraw(0)\n"
            "os.write(1, b'READY')\n"
            "while True:\n"
            " data = os.read(0, 65536)\n"
            " if data == b'EXIT': raise SystemExit(23)\n"
            " os.write(1, data)\n"
        )
        process = subprocess.Popen(
            [str(BRIDGE), "tui", "--", sys.executable, "-u", "-c", child_code],
            stdin=slave, stdout=slave, stderr=slave,
            env={**self.remote_env, "DOTFILES_ROOT": str(ROOT)},
            start_new_session=True,
        )
        os.close(slave)
        received = bytearray()

        def read_until(marker):
            deadline = time.monotonic() + 10
            while marker not in received:
                ready, _, _ = select.select([master], [], [], max(0, deadline - time.monotonic()))
                if not ready:
                    self.fail(f"TUI output timed out: {received!r}")
                received.extend(os.read(master, 65536))
            end = received.index(marker) + len(marker)
            data = bytes(received[:end])
            del received[:end]
            return data

        def verify_image(packet):
            path = shlex.split(packet.split(BRACKET_START)[-1].removesuffix(BRACKET_END).decode())[0]
            self.assertEqual(Path(path).read_bytes(), PNG)
            self.assertEqual(stat.S_IMODE(Path(path).stat().st_mode), 0o600)

        endpoint = tui_socket(self.session)
        route = forward_route(self.session)
        try:
            read_until(b"READY")
            os.write(master, b"\x16")
            verify_image(read_until(BRACKET_END))
            packet = b"image/png\0" + PNG
            self.assertEqual(request_operation(endpoint, b"I", packet), b"")
            verify_image(read_until(BRACKET_END))

            xprop = self.directory / "bin/xprop"
            xprop.write_text(f'#!/bin/sh\nprintf \'_ZMX_SESSION(UTF8_STRING) = "{self.session}"\\n\'\n')
            xprop.chmod(0o755)
            forward_route(self.session, str(endpoint))
            self.run_bridge("paste-image-window", "123")
            verify_image(read_until(BRACKET_END))

            text = BRACKET_START + b"text containing \x16" + BRACKET_END
            os.write(master, text)
            self.assertEqual(read_until(BRACKET_END), text)
            os.write(master, b"EXIT")
            self.assertEqual(process.wait(timeout=5), 23)
            self.assertFalse(endpoint.exists())
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
            route.unlink(missing_ok=True)
            endpoint.unlink(missing_ok=True)
            os.close(master)

    def test_rejects_unsafe_path_and_protocol(self):
        self.path.symlink_to(self.clipboard)
        failure = self.run_bridge("prepare", self.session, check=False)
        self.assertNotEqual(failure.returncode, 0)
        self.assertEqual(self.clipboard.read_bytes(), b"")
        self.path.unlink()
        self.serve()
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(2)
            client.connect(str(self.path))
            client.sendall(b"invalid")
            client.shutdown(socket.SHUT_WR)
            self.assertTrue(client.recv(1024).startswith(b"\1invalid"))

    def test_neovim_clipboard(self):
        self.serve()
        home = self.directory / "home"
        home.mkdir()
        (home / ".dotfiles").symlink_to(ROOT)
        env = {
            **self.remote_env,
            "HOME": str(home),
            "XDG_CONFIG_HOME": str(self.directory / "config"),
            "XDG_CACHE_HOME": str(self.directory / "cache"),
            "XDG_DATA_HOME": str(self.directory / "data"),
            "XDG_STATE_HOME": str(self.directory / "state"),
            "XDG_RUNTIME_DIR": str(self.directory),
            "TEST_NVIM_PLUGINS": str(
                Path.home() / ".local/share/nvim/site/pack/hm/start"
            ),
        }
        result = subprocess.run(
            ["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-l",
             str(ROOT / "nvim.configsymlink/test_remote_clipboard.lua")],
            env=env,
            capture_output=True,
            timeout=30,
            check=False,
        )
        self.assertEqual(result.returncode, 0, (result.stdout + result.stderr).decode())

    @unittest.skipUnless(os.environ.get("CLIPBOARD_TEST_SSH_HOST"), "no SSH test host selected")
    def test_real_ssh_forward(self):
        self.serve()
        host = os.environ["CLIPBOARD_TEST_SSH_HOST"]
        ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
        helper = "~/.dotfiles/bin/clipboard-bridge"
        prepared = subprocess.run(
            [*ssh, host, f"{helper} prepare {shlex.quote(self.session)}"],
            check=True, capture_output=True, timeout=30,
        )
        remote_path = prepared.stdout.decode().strip()

        def cleanup():
            subprocess.run(
                [*ssh, host, f"rm -f -- {shlex.quote(remote_path)}"],
                check=False, capture_output=True, timeout=30,
            )

        self.addCleanup(cleanup)
        lua = (
            'package.path=vim.fn.expand("~/.dotfiles/nvim.configsymlink/lua/?.lua;")..package.path;'
            'assert(require("remote-clipboard").setup());'
            'vim.fn.setreg("+","nvim live probe");'
            'assert(vim.fn.getreg("+")=="nvim live probe")'
        )
        url = "https://example.org/path?q=a%20b&view=(all)#history"
        command = (
            f"export ZMX_SESSION={shlex.quote(self.session)}; "
            "zsh -fc 'fpath=(~/.dotfiles/zsh/functions $fpath); "
            "autoload -Uz c p; c && p' && "
            f"nvim --headless -u NONE -i NONE -c {shlex.quote('lua ' + lua)} -c 'qa!' && "
            f"{helper} open-url {shlex.quote(url)}"
        )
        text = "SSH clipboard 한글\nwith trailing newline\n".encode()
        result = subprocess.run(
            [*ssh, "-o", "ExitOnForwardFailure=yes",
             "-R", f"{remote_path}:{self.path}", host, command],
            input=text, capture_output=True, timeout=30, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(result.stdout, text)
        self.assertEqual(self.clipboard.read_bytes(), b"nvim live probe")
        self.assertEqual(self.opened_url.read_text(), url)

        self.clipboard.write_bytes(PNG)
        subprocess.run(
            [*ssh, host, f"{helper} prepare {shlex.quote(self.session)}"],
            check=True, capture_output=True, timeout=30,
        )
        local_tui = self.directory / "ssh-tui.sock"
        remote_tui = str(Path(remote_path).with_suffix(".tui.sock"))
        child_code = (
            "import os, tty\n"
            "tty.setraw(0)\n"
            "os.write(1,b'READY')\n"
            "while True:\n"
            " data=os.read(0,65536)\n"
            " if data==b'EXIT': raise SystemExit(23)\n"
            " os.write(1,data)\n"
        )
        command = (
            f"export ZMX_SESSION={shlex.quote(self.session)}; "
            f"exec {helper} tui -- python3 -u -c {shlex.quote(child_code)}"
        )
        process = subprocess.Popen(
            [*ssh, "-tt", "-o", "ExitOnForwardFailure=yes",
             "-R", f"{remote_path}:{self.path}",
             "-L", f"{local_tui}:{remote_tui}", host, command],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        received = bytearray()
        images = []

        def read_until(marker):
            deadline = time.monotonic() + 20
            while marker not in received:
                ready, _, _ = select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))
                if not ready:
                    self.fail(f"SSH TUI output timed out: {received!r}")
                data = os.read(process.stdout.fileno(), 65536)
                if not data:
                    self.fail(process.stderr.read().decode())
                received.extend(data)
            end = received.index(marker) + len(marker)
            data = bytes(received[:end])
            del received[:end]
            return data

        def verify_image():
            data = read_until(BRACKET_END)
            image = shlex.split(data.split(BRACKET_START)[-1].removesuffix(BRACKET_END).decode())[0]
            images.append(image)
            digest = subprocess.check_output(
                [*ssh, host, f"sha256sum -- {shlex.quote(image)}"], timeout=30,
            ).decode().split()[0]
            self.assertEqual(digest, hashlib.sha256(PNG).hexdigest())

        try:
            read_until(b"READY")
            process.stdin.write(b"\x16")
            process.stdin.flush()
            verify_image()
            request_operation(local_tui, b"I", b"image/png\0" + PNG)
            verify_image()
            process.stdin.write(b"EXIT")
            process.stdin.flush()
            self.assertEqual(process.wait(timeout=10), 23)
        finally:
            if process.poll() is None:
                process.terminate()
            process.communicate(timeout=10)
            if images:
                paths = " ".join(shlex.quote(path) for path in images)
                directory = shlex.quote(str(Path(images[0]).parent))
                subprocess.run(
                    [*ssh, host, f"rm -f -- {paths}; rmdir -- {directory}"],
                    capture_output=True, timeout=30, check=False,
                )


if __name__ == "__main__":
    unittest.main()
