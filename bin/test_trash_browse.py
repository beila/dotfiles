#!/usr/bin/python3
"""Exercise the trash picker with real fzf and a private GVfs session."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
from urllib.parse import quote

import pexpect


PICKER = str(Path(__file__).with_name("trash-browse").resolve())


def exercise(scratch):
    store = Path(os.environ["XDG_DATA_HOME"]) / "Trash"
    files = store / "files"
    files.mkdir(parents=True)
    (store / "info").mkdir()

    def entry(name, original):
        (store / "info" / (name + ".trashinfo")).write_text(
            f"[Trash Info]\nPath={quote(os.fsencode(original))}\nDeletionDate=2026-01-02T03:04:05\n"
        )
        return files / name

    original = scratch / "reports" / "notes '$v'\told\ncopy.txt"
    report = entry("draft % notes.txt", original)
    report.write_text("sample report line\n")
    archive = entry("folder", scratch / "folder")
    archive.mkdir()
    (archive / ".hidden").touch()
    (archive / "subdir").mkdir()
    entry("bytes", scratch / "bytes").write_bytes(b"\x00\x01\xff")
    entry("link", scratch / "link").symlink_to(original)
    raw_name = scratch / os.fsdecode(b"raw-\xff\\x2f")
    entry(raw_name.name, raw_name).write_text("raw name contents")

    def preview(name):
        return subprocess.check_output([PICKER, "--preview", "trash:///" + quote(os.fsencode(name))], text=True)

    report_preview = preview(report.name)
    for part in ("2026-01-02 03:04:05", "notes '$v'\\told\\ncopy.txt", "sample report line", "Size"):
        assert part in report_preview, report_preview
    listing = preview("folder")
    assert ".hidden" in listing and "subdir/" in listing, listing
    assert "00 01 ff" in preview("bytes")
    assert "Target" in preview("link")
    assert "raw name contents" in preview(raw_name.name)

    def picker(query):
        return pexpect.spawn(PICKER, [query], encoding="utf-8", timeout=8, dimensions=(35, 160))

    with picker("reports") as term:
        term.expect_exact("sample report line")
        term.send("\r")
        term.expect_exact("trash:///draft%20%25%20notes.txt")
        term.expect(pexpect.EOF)
    assert report.exists() and not original.exists()

    original.parent.mkdir()
    original.write_text("keep existing file")
    with picker("reports") as term:
        term.expect_exact("sample report line")
        term.sendcontrol("r")
        term.expect_exact("original path is occupied")
        assert original.read_text() == "keep existing file" and report.exists()
        original.unlink()
        original.parent.rmdir()
        term.sendcontrol("r")
        term.expect_exact("Restored to ")
        assert original.read_text() == "sample report line\n" and not report.exists()
        term.send("\x1b")
        term.expect(pexpect.EOF)
    assert archive.exists()
    with picker("folder") as term:
        term.expect_exact("subdir/")
        term.sendcontrol("r")
        term.expect_exact("Restored to ")
        assert (scratch / "folder" / ".hidden").is_file() and not archive.exists()
        term.send("\x1b")
        term.expect(pexpect.EOF)
    with picker("link") as term:
        term.expect_exact("Target")
        term.sendcontrol("r")
        term.expect_exact("Restored to ")
        assert (scratch / "link").readlink() == original
        term.send("\x1b")
        term.expect(pexpect.EOF)
    with picker("raw-") as term:
        term.expect_exact("raw name contents")
        term.sendcontrol("r")
        term.expect_exact("Restored to ")
        assert raw_name.read_text() == "raw name contents"
        term.send("\x1b")
        term.expect(pexpect.EOF)
    with picker("bytes") as term:
        term.expect_exact("00 01 ff")
        term.sendcontrol("r")
        term.expect_exact("Trash is empty.")
        term.expect(pexpect.EOF)
    assert (scratch / "bytes").read_bytes() == b"\x00\x01\xff"


if __name__ == "__main__":
    if len(sys.argv) > 1:
        exercise(Path(sys.argv[1]))
        print("Trash preview, selection, restore, and collision checks passed.")
    else:
        with tempfile.TemporaryDirectory(prefix="trash-browse-test-") as tmp:
            runtime = Path(tmp) / "runtime"
            runtime.mkdir(mode=0o700)
            env = dict(os.environ, XDG_DATA_HOME=tmp + "/data", XDG_RUNTIME_DIR=str(runtime),
                       XDG_CACHE_HOME=tmp + "/cache", LC_ALL="C.UTF-8", TERM="xterm-256color",
                       FZF_DEFAULT_OPTS="", GVFS_DISABLE_FUSE="1")
            sys.exit(subprocess.call(["dbus-run-session", "--", sys.executable, __file__, tmp], env=env))
