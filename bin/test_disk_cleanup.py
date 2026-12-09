import contextlib
import importlib.machinery
import importlib.util
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch


loader = importlib.machinery.SourceFileLoader("disk_cleanup", str(Path(__file__).with_name("disk-cleanup")))
cleanup = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
sys.dont_write_bytecode = True
loader.exec_module(cleanup)


class PressureTests(unittest.TestCase):
    def test_defaults_and_overrides(self):
        gib = cleanup.GIB
        self.assertEqual(gib, cleanup.threshold(None, 20 * gib, 5, 10))
        self.assertEqual(10 * gib, cleanup.threshold(None, 650 * gib, 5, 10))
        self.assertEqual(20 * gib, cleanup.threshold(None, 650 * gib, 10, 20))
        self.assertEqual(3 * gib, cleanup.threshold("15%", 20 * gib, 0, 0))
        self.assertEqual(3 * gib, cleanup.threshold("3GiB", 20 * gib, 0, 0))
        with self.assertRaises(ValueError):
            cleanup.threshold("-1%", 20 * gib, 0, 0)

    def test_healthy_and_preview_do_not_clean(self):
        cleaner = Mock()
        with patch.object(cleanup, "space", return_value=(100, 10)), contextlib.redirect_stdout(io.StringIO()):
            self.assertTrue(cleanup.collect("/", [("cache", cleaner)], 10, 20, False))
            self.assertTrue(cleanup.collect("/", [("cache", cleaner)], 15, 20, True))
        cleaner.assert_not_called()

    def test_recheck_and_stop_even_when_a_cleaner_fails(self):
        failed = Mock(side_effect=OSError("busy"))
        first, second, unnecessary = Mock(), Mock(), Mock()
        cleaners = list(zip(["failed", "first", "second", "unnecessary"], [failed, first, second, unnecessary]))
        readings = [(100, value) for value in (5, 5, 5, 5, 12, 12, 21)]
        with patch.object(cleanup, "space", side_effect=readings), patch.object(cleanup, "report"):
            self.assertTrue(cleanup.collect("/", cleaners, 10, 20, False))
        first.assert_called_once_with(15, 20)
        second.assert_called_once_with(8, 20)
        unnecessary.assert_not_called()

    def test_watch_only_probes_space_until_pressure(self):
        path = Path("/tmp")
        disks = {path.stat().st_dev: (path, 10, 20)}
        args = SimpleNamespace(watch=4, repo=[], dry_run=False)
        now = [0]
        samples = []
        def sleep(seconds):
            now[0] += seconds
        def space(_):
            samples.append(now[0])
            return 100, 9 if now[0] >= 2 else 50
        with patch.object(cleanup.time, "monotonic", side_effect=lambda: now[0]), \
                patch.object(cleanup.time, "sleep", side_effect=sleep), patch.object(cleanup, "space", side_effect=space), \
                patch.object(cleanup, "cleanup_lock", return_value=contextlib.nullcontext(True)) as lock, \
                patch.object(cleanup, "available_sources", return_value=[]) as discover, \
                patch.object(cleanup, "collect", return_value=False) as collect:
            self.assertEqual(0, cleanup.watch(disks, args))
        self.assertEqual([0, 1, 2], samples)
        lock.assert_called_once()
        discover.assert_called_once()
        collect.assert_called_once()

    def test_watch_reaches_target_before_cache_discovery(self):
        path = Path("/tmp")
        device = path.stat().st_dev
        def later_cleaners():
            self.fail("enumerated cache tools after trash met the target")
            yield
        trash = Mock()
        with patch.object(cleanup, "trash_sources", return_value=[("trash", trash)]), \
                patch.object(cleanup, "space", side_effect=[(100, n) for n in (5, 5, 21)]), \
                patch.object(cleanup, "report"):
            actions = cleanup.actions_for(path, device, later_cleaners())
            self.assertTrue(cleanup.collect(path, actions, 10, 20, False))
        trash.assert_called_once_with(15, 20)

    def test_unmet_target(self):
        with patch.object(cleanup, "space", return_value=(100, 5)), patch.object(cleanup, "report"):
            self.assertFalse(cleanup.collect("/", [], 10, 20, False))

    def test_selected_device_only_and_duplicate_paths(self):
        root = Path("/tmp")
        other = Path("/dev/shm")
        if not other.is_dir() or other.stat().st_dev == root.stat().st_dev:
            self.skipTest("needs a second filesystem")
        sources = [(root, "included", Mock()), (other, "excluded", Mock())]
        output = io.StringIO()
        with patch.object(sys, "argv", ["disk-cleanup", "--dry-run", "--path", str(root), "--path", str(root)]), \
                patch.object(cleanup, "available_sources", return_value=sources), contextlib.redirect_stdout(output):
            self.assertEqual(0, cleanup.main())
        self.assertEqual(1, output.getvalue().count("included"))
        self.assertNotIn("excluded", output.getvalue())

    def test_docker_reserve_and_git_repack_headroom(self):
        docker = ["docker", "--host", "unix:///var/run/docker.sock"]
        with patch.object(cleanup, "query", return_value="Build Cache\t10GB"), patch.object(cleanup, "run") as run:
            cleanup.trim_docker_builder(docker, 3_000_000_000, 0)
            run.assert_called_once_with(*docker, "builder", "prune", "--force", "--filter", "until=168h",
                                        "--keep-storage", "7000000000B", DOCKER_BUILDKIT="0")
        with patch.object(cleanup, "query", return_value="size: 3000\nsize-pack: 10000"), \
                patch.object(cleanup, "space", return_value=(10**9, 1024)), \
                patch.object(cleanup, "report"), patch.object(cleanup, "run") as run:
            cleanup.repo_gc("/repo", "/repo/.git/objects", 1024, 2048)
            run.assert_not_called()

    @unittest.skipUnless(shutil.which("jj") and shutil.which("git"), "needs jj and Git")
    def test_jj_gc_keeps_history_and_skips_repeat_repacks(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, XDG_CACHE_HOME=tmp,
                XDG_CONFIG_HOME=tmp, XDG_STATE_HOME=tmp, GIT_CONFIG_GLOBAL=os.devnull,
                GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="example.test", GIT_CONFIG_VALUE_0="preserved"):
            root = Path(tmp)
            repo = root / "colocated"
            subprocess.run(["jj", "--quiet", "git", "init", "--colocate", repo], check=True)
            objects = repo / ".git/objects"
            (repo / "pending").touch()
            actions = [(name, action) for path, name, action in cleanup.git_sources([repo]) if path == objects]
            self.assertEqual([f"jj GC for {repo}"], [name for name, _ in actions])
            op = ["jj", "--ignore-working-copy", "-R", repo, "op", "log", "--no-graph", "-T", "id"]
            before = subprocess.check_output(op)
            with patch.object(cleanup, "run", wraps=cleanup.run) as run:
                action = actions[0][1]
                action(1, 2)
                action(1, 2)
                run.assert_called_once()
                self.assertEqual(("jj", "--ignore-working-copy", "-R", repo, "util", "gc"), run.call_args.args)
                self.assertGreater(int(run.call_args.kwargs["GIT_CONFIG_COUNT"]), 1)
                self.assertNotIn("GIT_CONFIG_KEY_0", run.call_args.kwargs)
            self.assertEqual(before, subprocess.check_output(op))
            self.assertTrue((repo / "pending").exists())
            self.assertEqual(b"", subprocess.check_output(["jj", "--ignore-working-copy", "-R", repo, "file", "list"]))

    @unittest.skipUnless(all(shutil.which(tool) for tool in ("git", "jj", "plocate", "updatedb")),
                         "needs Git, jj and plocate")
    def test_git_discovery_from_home_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            db = home / ".cache/plocate.db"
            db.parent.mkdir(parents=True)
            checkout = home / "source\nwith spaces"
            subrepo = checkout / "nested"
            detached = home / "jj-only"
            ignored = home / "node_modules/ignored"
            build_copy = home / "workspace/build/copy"
            stale = home / "stale/nested/.git"
            separate_store = root / "standalone-store"
            registered = root / "registered"
            explicit = root / "explicit"

            def fixture_stores():
                return [(objects, name) for objects, name, _ in cleanup.git_sources([explicit]) if root in objects.parents]

            with patch.dict(os.environ, HOME=str(home), GIT_CONFIG_GLOBAL=str(home / ".gitconfig"),
                            GIT_CONFIG_NOSYSTEM="1", XDG_CONFIG_HOME=str(home / ".config"),
                            XDG_STATE_HOME=str(home / ".local/state")):
                for repo in (checkout, subrepo, ignored, build_copy, registered, explicit):
                    subprocess.run(["git", "init", "-q", repo], check=True)
                subprocess.run(["git", "init", "-q", "--separate-git-dir", separate_store, home / "gitfile"], check=True)
                (home / "workspace/packageInfo").touch()
                stale.mkdir(parents=True)
                subprocess.run(["git", "-C", checkout, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                                "commit", "-q", "--allow-empty", "-m", "init"], check=True)
                subprocess.run(["git", "-C", checkout, "worktree", "add", "-q", "--detach", home / "linked"], check=True)
                subprocess.run(["jj", "--quiet", "git", "init", "--colocate", checkout], check=True)
                subprocess.run(["jj", "--quiet", "-R", checkout, "workspace", "add", home / "jj-linked"], check=True)
                subprocess.run(["jj", "--quiet", "git", "init", "--no-colocate", detached], check=True)
                subprocess.run(["git", "config", "--global", "maintenance.repo", str(registered)], check=True)
                subprocess.run(["updatedb", "--config-file", os.devnull, "--database-root", home,
                                "--require-visibility", "0", "--output", db], check=True)
                stale.rmdir()
                subprocess.run(["git", "init", "-q", home / "stale"], check=True)

                jj_objects = Path(cleanup.query("jj", "--ignore-working-copy", "-R", detached, "git", "root")) / "objects"
                expected = [repo / ".git/objects" for repo in (checkout, subrepo, registered, explicit)]
                stores = fixture_stores()
                self.assertCountEqual([objects for objects, _ in stores], [*expected, jj_objects, separate_store / "objects"])
                names = dict(stores)
                self.assertTrue(names[checkout / ".git/objects"].startswith("jj GC for "))
                self.assertEqual(names[jj_objects], f"jj GC for {detached}")
                self.assertEqual(names[subrepo / ".git/objects"], f"Git GC for {subrepo}")

                subprocess.run(["jj", "--quiet", "git", "init", "--git-repo", checkout, home / "second-jj"], check=True)
                shared = checkout / ".git/objects"
                collectors = [name for objects, name, _ in cleanup.git_sources([home / "second-jj"]) if objects == shared]
                self.assertEqual([f"Git GC for shared store {checkout / '.git'}"], collectors)
                db.unlink()
                self.assertCountEqual([objects for objects, _ in fixture_stores()],
                                      [repo / ".git/objects" for repo in (registered, explicit)])

    @unittest.skipUnless(shutil.which("trash-empty"), "needs trash-cli")
    def test_trash_uses_deletion_date_and_keeps_recent_files(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_DATA_HOME=tmp):
            trash = Path(tmp) / "Trash"
            (trash / "info").mkdir(parents=True)
            (trash / "files").mkdir()
            for name, date in [("expired", "2001-01-01"), ("recent", "2099-01-01")]:
                (trash / "files" / name).touch()
                (trash / "info" / f"{name}.trashinfo").write_text(
                    f"[Trash Info]\nPath=/example/{name}\nDeletionDate={date}T00:00:00\n")
            actions = dict(cleanup.trash_sources(Path(tmp)))
            actions[f"Trash older than 30 days in {trash}"](1, 2)
            self.assertFalse((trash / "files/expired").exists())
            self.assertTrue((trash / "files/recent").exists())

    @unittest.skipUnless(shutil.which("ccache") and shutil.which("cc"), "needs ccache and a C compiler")
    def test_partial_ccache_trim_preserves_unlimited_setting(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp) / "cache"
            conf = Path(tmp) / "ccache.conf"
            conf.write_text(f"cache_dir = {cache}\nmax_size = 0\n")
            with patch.dict(os.environ, CCACHE_CONFIGPATH=str(conf)):
                for number in range(40):
                    source = Path(tmp) / "sample.c"
                    source.write_text(f"int result(void) {{ return {number}; }}\n")
                    subprocess.run(["ccache", "cc", "-c", source, "-o", Path(tmp) / "sample.o"], check=True)
                def size_kib():
                    return int(dict(line.split() for line in cleanup.query("ccache", "--print-stats").splitlines())
                               ["cache_size_kibibyte"])
                before = size_kib()
                cleanup.trim_ccache(cache, before * 512, 0)
                self.assertLess(size_kib(), before)
                self.assertGreater(size_kib(), 0)
                self.assertEqual("0", cleanup.query("ccache", "-k", "max_size"))


if __name__ == "__main__":
    unittest.main()
