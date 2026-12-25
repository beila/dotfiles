import contextlib
import importlib.machinery
import importlib.util
import io
import os
import shutil
import subprocess
import sys
import tempfile
import time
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
        path = Path("/tmp")
        defaults = SimpleNamespace(low=None, target=None)
        for capacity, low, target in [(20, 1, 2), (650, 10, 45)]:
            with patch.object(cleanup, "space", return_value=(capacity * gib, 0)):
                limits = cleanup.filesystem_limits([path], defaults)
                self.assertEqual((path, low * gib, target * gib), limits[path.stat().st_dev])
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

    def test_reserve_cleans_above_low_threshold_and_skips_when_ready(self):
        gib = cleanup.GIB
        free = 27 * gib
        def release(deficit, target):
            nonlocal free
            free += deficit
        cleaner = Mock(side_effect=release)
        unavailable = Mock(side_effect=OSError("cache unavailable"))
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(cleanup, "coordination_directory", return_value=Path(tmp)), \
                patch.object(cleanup, "space", side_effect=lambda path: (650 * gib, free)), \
                patch.object(cleanup, "actions_for", return_value=[("first", unavailable), ("second", cleaner)]), \
                patch.object(cleanup, "report"):
            args = ["disk-cleanup", "--path", tmp]
            with patch.object(sys, "argv", args):
                self.assertEqual(0, cleanup.main())
                cleaner.assert_not_called()
            with patch.object(sys, "argv", args + ["--reserve"]):
                self.assertEqual(0, cleanup.main())
                self.assertEqual(0, cleanup.main())
                cleaner.assert_called_once_with(18 * gib, 45 * gib)

    def test_recheck_and_stop_even_when_a_cleaner_fails(self):
        failed = Mock(side_effect=OSError("busy"))
        first, second, unnecessary = Mock(), Mock(), Mock()
        cleaners = list(zip(["failed", "first", "second", "unnecessary"], [failed, first, second, unnecessary]))
        readings = [(100, value) for value in (5, 5, 5, 5, 12, 12, 21)]
        with patch.object(cleanup, "space", side_effect=readings), patch.object(cleanup, "report") as report:
            self.assertFalse(cleanup.collect("/", cleaners, 10, 20, False))
        self.assertIn("failed: busy", report.call_args.args[0])
        self.assertTrue(report.call_args.kwargs["error"])
        first.assert_called_once_with(15, 20)
        second.assert_called_once_with(8, 20)
        unnecessary.assert_not_called()

    def test_watch_only_probes_space_until_pressure(self):
        now = [0]
        gib = cleanup.GIB
        readings = {0: 21, 120: 8, 240: 3, 360: 0, 480: 0, 600: 0}
        def sleep(seconds):
            now[0] += seconds
        def record_pass(*args, **kwargs):
            self.assertEqual(480, now[0])
            return True
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(cleanup.time, "monotonic", side_effect=lambda: now[0]), \
                patch.object(cleanup.time, "time", side_effect=lambda: now[0]), \
                patch.object(cleanup.time, "sleep", side_effect=sleep) as sleeps, \
                patch.object(cleanup, "space", side_effect=lambda _: (100*gib, readings[now[0]]*gib)), \
                patch.object(cleanup, "coordination_directory", return_value=Path(tmp)), \
                patch.object(cleanup, "available_sources", return_value=[]) as discover, \
                patch.object(cleanup, "collect", side_effect=record_pass) as collect:
            root = Path(tmp)
            disks = {root.stat().st_dev: (root, 10*gib, 20*gib)}
            args = SimpleNamespace(watch=601, check=False, repo=[], dry_run=False)
            self.assertEqual(0, cleanup.watch(disks, args))
            self.assertEqual([120, 120, 120, 120, 120, 1], [c.args[0] for c in sleeps.call_args_list])
            args.check = True
            args.watch = None
            readings[601] = 0
            self.assertEqual(0, cleanup.watch(disks, args))
        discover.assert_called_once()
        collect.assert_called_once()

    def test_automatic_recovery_rearms_on_first_sample_at_target(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(cleanup, "coordination_directory", return_value=Path(tmp)), \
                patch.object(sys, "argv", ["disk-cleanup", "--check", "--path", tmp]), \
                patch.object(cleanup, "collect", return_value=True) as collect:
            gib = cleanup.GIB
            samples = [(1, 0), (1, 1), (10, 1), (1, 1), (1, 1), (44, 1), (45, 1), (1, 1), (1, 2)]
            for index, (free, expected_passes) in enumerate(samples):
                now = 120 * index
                with patch.object(cleanup.time, "time", return_value=now), \
                        patch.object(cleanup, "space", return_value=(650*gib, free*gib)):
                    self.assertEqual(0, cleanup.main())
                self.assertEqual(expected_passes, collect.call_count)

    def test_older_recovering_record_uses_current_reserve(self):
        previous = {"phase": "recovering", "since": 119}
        self.assertEqual({"phase": "spent"}, cleanup.incident_state(previous, 15, 10, 20, 120))
        self.assertEqual({}, cleanup.incident_state(previous, 20, 10, 20, 120))

    def test_automatic_pass_stops_when_freed_space_is_consumed(self):
        cleaners = [Mock(), Mock(), Mock()]
        mib = 1024 ** 2
        readings = [(1000*mib, free*mib) for free in (10, 10, 130, 20)]
        with patch.object(cleanup, "space", side_effect=readings), patch.object(cleanup, "report"):
            self.assertFalse(cleanup.collect("/", list(zip("abc", cleaners)), 50*mib, 200*mib, False, automatic=True))
        cleaners[0].assert_called_once()
        cleaners[1].assert_not_called()
        cleaners[2].assert_not_called()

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
            actions = cleanup.actions_for(path, device, later_cleaners(), [])
            self.assertTrue(cleanup.collect(path, actions, 10, 20, False))
        trash.assert_called_once_with(15, 20)

    def test_unmet_target(self):
        with patch.object(cleanup, "space", return_value=(100, 5)), patch.object(cleanup, "report"):
            self.assertFalse(cleanup.collect("/", [], 10, 20, False))

    def test_vanished_build_is_skipped_and_cleanup_reaches_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            build = home / "build"
            build.mkdir()
            stamp = cleanup.build_stamp(build, set())
            build.rmdir()
            free = 5

            def recover(deficit, target):
                nonlocal free
                free += deficit

            actions = [("missing build", lambda *args: cleanup.clean_build(build, stamp, {}, *args)),
                       ("next cleaner", recover)]
            with patch.object(cleanup, "space", side_effect=lambda _: (100, free)), \
                    patch.object(cleanup, "report") as report:
                self.assertTrue(cleanup.collect(home, actions, 10, 20, False, automatic=True))
            self.assertEqual(20, free)
            self.assertFalse(any(call.kwargs.get("error") for call in report.call_args_list))

    def test_missing_git_during_build_revalidation_is_a_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            build = Path(tmp) / "build"
            build.mkdir()
            stamp = cleanup.build_stamp(build, set())
            missing_git = FileNotFoundError(2, "No such file or directory", "git")
            with patch.object(cleanup, "ignored_build_command", side_effect=missing_git), \
                    self.assertRaises(FileNotFoundError):
                cleanup.clean_build(build, stamp, {}, 1, 20)

    def test_selected_device_only_and_duplicate_paths(self):
        root = Path("/tmp")
        other = Path("/dev/shm")
        if not other.is_dir() or other.stat().st_dev == root.stat().st_dev:
            self.skipTest("needs a second filesystem")
        sources = [(root, "included", Mock()), (other, "excluded", Mock())]
        output = io.StringIO()
        with patch.object(sys, "argv", ["disk-cleanup", "--dry-run", "--path", str(root), "--path", str(root)]), \
                patch.object(cleanup, "available_sources", return_value=sources), \
                patch.object(cleanup, "build_actions", return_value=[]), \
                patch.object(cleanup, "git_sources", return_value=[]), contextlib.redirect_stdout(output):
            self.assertEqual(0, cleanup.main())
        self.assertEqual(1, output.getvalue().count("included"))
        self.assertNotIn("excluded", output.getvalue())

    @unittest.skipUnless(shutil.which("git") and shutil.which("fd"), "needs Git and fd")
    def test_ignored_builds_by_newest_write_and_stop_at_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            a, b = home / "one", home / "two\nwith spaces"
            for repo in (a, b):
                subprocess.run(["git", "init", "-q", repo], check=True)
                (repo / ".gitignore").write_text("build/\nbuild_*/\n!build_keep/\n")
            oldest = b / "build_[literal]"
            newest = a / "nested/build"
            tracked = a / "build_tracked"
            nested = a / "build_repo"
            outside = Path(tmp) / "outside/build"
            for directory in (oldest, newest, tracked, nested, a / "build_keep", a / "build-other", outside,
                              home / "no-repository/build", home / ".local/share/Trash/files/build"):
                directory.mkdir(parents=True)
                (directory / "object").touch()
            subprocess.run(["git", "-C", a, "add", "-f", "--", "build_tracked/object"], check=True)
            subprocess.run(["git", "init", "-q", nested / "checkout"], check=True)
            (a / "build_link").symlink_to(outside, target_is_directory=True)
            (oldest / "external-file").symlink_to(outside / "object")
            for entry in (oldest / "external-file", oldest / "object", oldest, newest):
                os.utime(entry, (5, 5), follow_symlinks=False)
            os.utime(newest / "object", (20, 20))
            args = ["disk-cleanup", "--dry-run", "--path", str(home)]
            with patch.dict(os.environ, HOME=str(home), XDG_DATA_HOME=str(home / ".local/share"),
                            GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1"), \
                    patch.object(sys, "argv", args), patch.object(cleanup, "available_sources", return_value=[]), \
                    patch.object(cleanup, "git_sources", return_value=[]), patch.object(cleanup, "trash_sources", return_value=[]):
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    self.assertEqual(0, cleanup.main())
                expected = [f"ignored build directory {p}" for p in (oldest, newest)]
                self.assertIn(", ".join(expected), output.getvalue())
                if shutil.which("updatedb") and shutil.which("plocate"):
                    db = home / ".cache/plocate.db"
                    db.parent.mkdir()
                    subprocess.run(["updatedb", "--config-file", os.devnull, "--database-root", home,
                                    "--require-visibility", "0", "--output", db], check=True)
                actions = list(cleanup.build_actions(home.stat().st_dev))
                self.assertEqual(expected, [name for name, _ in actions])
                with patch.object(cleanup, "space", side_effect=lambda _: (100, 5 if oldest.exists() else 20)), \
                        patch.object(cleanup, "report"):
                    self.assertTrue(cleanup.collect(home, actions, 10, 20, False))
            self.assertFalse(oldest.exists())
            for saved in (newest, tracked, outside, a / "build_keep", nested):
                self.assertTrue((saved / "object").exists())

    @unittest.skipUnless(shutil.which("git") and shutil.which("fd"), "needs Git and fd")
    def test_clean_build_preserves_siblings_under_an_ignored_ancestor(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, GIT_CONFIG_GLOBAL=os.devnull):
            home = Path(tmp)
            subprocess.run(["git", "init", "-q", home], check=True)
            (home / ".gitignore").write_text("node_modules/\n")
            package = home / "node_modules" / "package"
            build = package / "build"
            sibling = package / "package.json"
            other = home / "node_modules" / "other" / "build"
            for directory in (build, other):
                directory.mkdir(parents=True)
                (directory / "object").write_bytes(b"data")
            sibling.write_text("{}")
            actions = dict(cleanup.build_actions(home.stat().st_dev))
            self.assertTrue(actions[f"ignored build directory {build}"](1, 10**18))
            self.assertFalse(build.exists())
            self.assertTrue(sibling.exists())
            self.assertTrue((other / "object").exists())

    @unittest.skipUnless(shutil.which("git") and shutil.which("fd"), "needs Git and fd")
    def test_build_rechecks_edits_index_ignore_rules_and_mounts(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, GIT_CONFIG_GLOBAL=os.devnull):
            home = Path(tmp)
            subprocess.run(["git", "init", "-q", home], check=True)
            ignore = home / ".gitignore"
            ignore.write_text("build_*/\n")
            paths = [home / f"build_{kind}" for kind in ("edited", "tracked", "unignored", "mounted")]
            for path in paths:
                path.mkdir()
                (path / "object").touch()
            actions = list(cleanup.build_actions(home.stat().st_dev))
            self.assertEqual(4, len(actions))
            (paths[0] / "object").write_text("newer")
            os.utime(paths[0] / "object", (4_000_000_000, 4_000_000_000))
            subprocess.run(["git", "-C", home, "add", "-f", "build_tracked/object"], check=True)
            ignore.write_text("build_*/\n!build_unignored/\n")
            with patch.object(cleanup, "mount_points", return_value={paths[3] / "object"}):
                for _, action in actions:
                    action(1, 10**18)
            self.assertTrue(all((p / "object").exists() for p in paths))

    @unittest.skipUnless(shutil.which("git") and shutil.which("fd"), "needs Git and fd")
    def test_automatic_build_removal_stops_if_disk_stays_full(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, GIT_CONFIG_GLOBAL=os.devnull):
            home = Path(tmp)
            subprocess.run(["git", "init", "-q", home], check=True)
            (home / ".gitignore").write_text("build_*/\n")
            paths = [home / f"build_{i}" for i in range(3)]
            for i, path in enumerate(paths, 1):
                path.mkdir()
                if i > 1:
                    (path / "object").write_bytes(b"x" * 8192)
                    os.utime(path / "object", (i, i))
                os.utime(path, (i, i))
            with patch.object(cleanup, "space", return_value=(100, 0)), patch.object(cleanup, "report"):
                self.assertFalse(cleanup.collect(home, cleanup.build_actions(home.stat().st_dev),
                                                 10, 20, False, automatic=True))
            self.assertEqual([False, False, True], [path.exists() for path in paths])

    @unittest.skipUnless(all(shutil.which(tool) for tool in ("git", "jj", "fd")), "needs Git, jj and fd")
    def test_build_in_noncolocated_jj_preserves_tracked_files(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp,
                XDG_STATE_HOME=tmp, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1"):
            repo = Path(tmp) / "jj"
            subprocess.run(["jj", "--quiet", "git", "init", "--no-colocate", repo], check=True)
            tracked = repo / "build_tracked"
            tracked.mkdir()
            (tracked / "source").touch()
            subprocess.run(["jj", "--quiet", "-R", repo, "util", "snapshot"], check=True)
            (repo / ".gitignore").write_text("build_*/\n")
            ignored = repo / "build_object"
            ignored.mkdir()
            (ignored / "object").touch()
            actions = dict(cleanup.build_actions(repo.stat().st_dev))
            self.assertEqual([f"ignored build directory {ignored}"], list(actions))
            actions[f"ignored build directory {ignored}"](1, 10**18)
            self.assertFalse(ignored.exists())
            self.assertTrue((tracked / "source").exists())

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


class ReportingTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.notifications = self.root / "notifications"
        self.notifications.touch()
        env = patch.dict(os.environ, HOME=directory.name, LOG_ROOT=str(self.root / "logs"),
                         LOG_REL_BASE=directory.name, LOG_MACHINE_NAME="testhost", LOG_CONTEXT="", LOG_NOTIFY_KEY="",
                         LOG_NOTIFY_DEDUP_DIR=str(self.root / "dedup"), LOG_NOTIFY_DEDUP_WINDOW="21600",
                         LOG_KEEP_THRESHOLD="ERROR", LOG_NOTIFY_THRESHOLD="ERROR", LOG_NOTIFY_MODE="always",
                         LOG_NOTIFY_CMD=str(cleanup.DOTFILES / "bin/notify-webhook"), NOTIFY_BACKEND="mock",
                         NOTIFY_MOCK_FILE=str(self.notifications))
        env.start()
        self.addCleanup(env.stop)

    def alerts(self, expected):
        deadline = time.monotonic() + 3
        while len(lines := self.notifications.read_text().splitlines()) < expected and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertEqual(expected, len(lines))
        return lines

    def test_manual_and_scheduled_failures_share_dedup_across_free_space_readings(self):
        gib = cleanup.GIB
        def sample(free, now, *args):
            with patch.object(sys, "argv", ["disk-cleanup", "--path", str(self.root),
                                            "--low", "10GiB", "--target", "20GiB", *args]), \
                    patch.object(cleanup, "space", return_value=(650*gib, free*gib)), \
                    patch.object(cleanup.time, "time", return_value=now):
                return cleanup.main()
        with patch.object(cleanup, "coordination_directory", return_value=self.root), \
                patch.object(cleanup, "actions_for", return_value=[]), patch.object(cleanup.syslog, "syslog"), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(1, sample(1, 0))
            self.assertEqual(0, sample(3, 0, "--check"))
            self.assertEqual(1, sample(3, 120, "--check"))
            self.assertEqual(0, sample(3, 240, "--check"))
            logs = list((self.root / "logs/testhost").glob("disk-cleanup.*.log"))
            self.assertEqual(2, len(logs))
            text = "".join(log.read_text() for log in logs)
            for value in ("1.00", "3.00"):
                self.assertIn(f"[ERROR] {self.root}: {value} GiB free", text)
            self.assertIn("Free-space target missed.", self.alerts(1)[0])
            key, = (self.root / "dedup").iterdir()
            os.utime(key, (1, 1))
            self.assertEqual(1, sample(2, 360))
            self.alerts(2)

    def test_cleaner_failure_includes_stderr_even_if_another_cleaner_meets_target(self):
        def fail(*_):
            cleanup.run("sh", "-c", "echo 'fixture cache is locked' >&2; exit 7")
        actions = [("fixture cache", fail), ("another cache", Mock())]
        readings = [(100, n) for n in (5, 5, 5, 5, 21)]
        with patch.object(cleanup, "space", side_effect=readings), patch.object(cleanup.syslog, "syslog"), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertFalse(cleanup.collect(self.root, actions, 10, 20, False))
        [alert] = self.alerts(1)
        self.assertIn("fixture cache is locked", alert)
        self.assertIn("exit status 7", alert)
        self.assertNotIn("target missed", alert)

    @unittest.skipUnless(os.getenv("DISK_CLEANUP_TEST_LAUNCHER"), "needs the generated Home Manager launcher")
    def test_scheduled_launcher_reports_handled_and_startup_failures_once(self):
        launcher = os.environ["DISK_CLEANUP_TEST_LAUNCHER"]
        checkout = self.root / ".dotfiles"
        (checkout / "bin").mkdir(parents=True)
        (checkout / "script").symlink_to(cleanup.DOTFILES / "script")
        cleaner = checkout / "bin/disk-cleanup"
        cleaner.write_text(
            "import runpy, sys\n"
            f"sys.argv[1:] = ['--check', '--path', {str(self.root)!r}, '--low', 'fixture-invalid-threshold']\n"
            f"runpy.run_path({str(cleanup.DOTFILES / 'bin/disk-cleanup')!r}, run_name='__main__')\n"
        )
        notifier = self.root / "slow-notifier"
        notifier.write_text('#!/bin/sh\nsleep 0.2\nexec "$FIXTURE_NOTIFIER" "$@"\n')
        notifier.chmod(0o700)
        env = dict(os.environ, LOG_NOTIFY_MODE="auto", LOG_NOTIFY_CMD=str(notifier),
                   FIXTURE_NOTIFIER=os.environ["LOG_NOTIFY_CMD"])
        def invoke(status):
            result = subprocess.run([launcher], env=env, capture_output=True, text=True)
            self.assertEqual(status, result.returncode, result.stderr)
        invoke(1)
        self.assertIn("invalid size", self.notifications.read_text())
        invoke(1)
        self.assertIn("invalid size", self.alerts(1)[0])
        cleaner.unlink()
        invoke(2)
        self.assertIn("exited with status 2", self.notifications.read_text())
        invoke(2)
        self.assertIn("exited with status 2", self.alerts(2)[1])
        cleaner.write_text("raise SystemExit(0)\n")
        invoke(0)
        self.alerts(2)


if __name__ == "__main__":
    unittest.main()
