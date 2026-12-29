"""Keep a workstation preview port open while its owner process runs."""

import errno
import fcntl
import os
import select
import signal
import socket
import subprocess
import sys
import threading
from contextlib import ExitStack
from pathlib import Path

from clipboard_bridge import session_socket


def process_stat(pid):
    fields = Path(f"/proc/{pid}/stat").read_bytes().rsplit(b") ", 1)[1].split()
    return int(fields[1]), int(fields[19])


def shell_owner():
    """Find the session process that zmx launched, across just and PTY wrappers."""
    if not hasattr(os, "pidfd_open"):
        return None
    pid = os.getpid()
    try:
        while pid > 1:
            parent, started = process_stat(pid)
            if Path(f"/proc/{parent}/comm").read_bytes().strip() == b"zmx":
                try:
                    os.close(os.pidfd_open(pid))
                except OSError as error:
                    if error.errno in (errno.ENOSYS, errno.EPERM, errno.EACCES):
                        return None
                    raise
                return pid, started
            pid = parent
    except (FileNotFoundError, PermissionError):
        pass
    return None


def persistent_forward(host, owner, remote_port, *, fixed_port=None):
    pid, started = owner
    key = f"preview\0{pid}\0{started}\0{host}\0{remote_port}"
    if fixed_port is not None:
        key += f"\0fixed\0{fixed_port}"
    state = session_socket(key).with_suffix(".port")
    state.parent.mkdir(mode=0o700, exist_ok=True)
    with ExitStack() as stack:
        owner_fd = os.pidfd_open(pid)
        stack.callback(os.close, owner_fd)
        if process_stat(pid)[1] != started:
            raise RuntimeError("the preview owner process has exited")
        # Serialize publication so another attachment can read the port immediately.
        directory = os.open(state.parent, os.O_RDONLY | os.O_DIRECTORY)
        stack.callback(os.close, directory)
        fcntl.flock(directory, fcntl.LOCK_EX)
        lease = stack.enter_context(state.open("a+", encoding="ascii"))
        try:
            fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lease.seek(0)
            return int(lease.read())

        listener = stack.enter_context(socket.socket())
        preferred = remote_port if remote_port >= 20000 else 20000 + remote_port
        if fixed_port is not None:
            preferred = fixed_port
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            listener.bind(("127.0.0.1", preferred))
        except OSError as error:
            if error.errno != errno.EADDRINUSE:
                raise
            if fixed_port is not None:
                raise RuntimeError(f"local preview port {fixed_port} is already in use") from error
            listener.bind(("127.0.0.1", 0))
        listener.listen()
        port = listener.getsockname()[1]
        lease.seek(0)
        lease.truncate()
        lease.write(str(port))
        lease.flush()
        # The child inherits the lock and the bound port before the attachment releases either.
        child = subprocess.Popen(
            [sys.executable, __file__, host, str(remote_port), str(state),
             str(owner_fd), str(listener.fileno())],
            pass_fds=(lease.fileno(), owner_fd, listener.fileno()), start_new_session=True,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            cwd="/",
        )
        threading.Thread(target=child.wait, daemon=True).start()
        return port


def serve(host, remote_port, state, owner_fd, listener):
    control = str(state.with_suffix(".ssh"))
    relay = [
        "ssh", "-T", "-S", control, "-o", "ControlMaster=auto", "-o", "ControlPersist=30",
        "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=3", "-o", "ClearAllForwardings=yes",
        "-W", f"127.0.0.1:{remote_port}", "--", host,
    ]
    poll = select.poll()
    poll.register(owner_fd, select.POLLIN)
    poll.register(listener, select.POLLIN)
    children = set()
    try:
        while True:
            events = dict(poll.poll(1000 if children else None))
            if owner_fd in events:
                return
            children = {child for child in children if child.poll() is None}
            if listener.fileno() in events:
                connection, _ = listener.accept()
                with connection:
                    try:
                        child = subprocess.Popen(relay, stdin=connection, stdout=connection)
                    except OSError:
                        continue
                    children.add(child)
    finally:
        listener.close()
        for child in children:
            child.terminate()
        try:
            if Path(control).is_socket():
                subprocess.run(["ssh", "-F", "/dev/null", "-S", control, "-O", "exit", "localhost"],
                               timeout=3, check=False)
        finally:
            for child in children:
                try:
                    child.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
            state.unlink(missing_ok=True)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    serve(sys.argv[1], int(sys.argv[2]), Path(sys.argv[3]), int(sys.argv[4]),
          socket.socket(fileno=int(sys.argv[5])))
