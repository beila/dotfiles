#!/usr/bin/env python3

import importlib.util
import os
import pathlib
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import Mock, patch


class FakeStyle:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)


class FakeSurface:
    def write_to_png(self, path):
        pathlib.Path(path).write_bytes(b"\x89PNG\r\n\x1a\n")


def load_module():
    osd = types.ModuleType("osd")
    osd.HANGUL_SLOT_WIDTH_MM = 60.0
    osd.HANGUL_SLOT_HEIGHT_MM = 70.0
    osd.HANGUL_SLOT_OFFSET_X_FRAC = -0.015
    osd.HANGUL_SLOT_OFFSET_Y_FRAC = 0.02
    osd.OSDStyle = FakeStyle
    osd.display_on_all_monitors = lambda *_args, **_kwargs: None
    osd.render_surface = lambda *_args, **_kwargs: FakeSurface()
    osd.sibling_offset_mm = lambda reference, gap: -(reference.width_mm + gap)
    sys.modules["osd"] = osd

    asset = pathlib.Path(__file__).with_name("osd") / "assets" / "mw.svg"
    os.environ["MIDWAY_OSD_IMAGE"] = str(asset)
    path = pathlib.Path(__file__).with_name("bin") / "midway-osd.py"
    spec = importlib.util.spec_from_file_location("midway_osd", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


midway_osd = load_module()


class StatusTest(unittest.TestCase):
    def runner(self, output, returncode=0, error=None):
        def run(command, **_kwargs):
            self.assertEqual(command, [midway_osd._status_command()])
            if error is not None:
                raise error
            return subprocess.CompletedProcess(
                command,
                returncode,
                stdout=output,
            )

        return run

    def test_verified_valid(self):
        self.assertEqual(
            midway_osd.midway_status(
                self.runner("valid\t2000\t1000\tserver\t1500\n")
            ),
            (False, 2000),
        )

    def test_definite_invalid_states(self):
        for state, expiry in (
            ("invalid", 2000),
            ("expired", 999),
            ("missing", 0),
        ):
            self.assertEqual(
                midway_osd.midway_status(
                    self.runner(
                        f"{state}\t{expiry}\t1000\tserver\n",
                        returncode=1,
                    )
                ),
                (True, expiry),
            )

    def test_aea_invalid_hides_osd_and_uses_midway_expiry(self):
        # Any aea* reason hides the overlay, including a future variant not
        # in the original fixed set — the rule is a prefix, not a denylist.
        for reason in ("aea-cookie", "aea-missing", "aea-posture", "aea-future"):
            self.assertEqual(
                midway_osd.midway_status(
                    self.runner(
                        f"invalid\t2000\t1000\t{reason}\t1200\n",
                        returncode=1,
                    )
                ),
                (False, 2000),
            )

    def test_midway_server_invalid_shows_osd(self):
        # A genuine Midway server rejection (reason=server, reached only when
        # AEA is valid) must still show the overlay.
        self.assertEqual(
            midway_osd.midway_status(
                self.runner(
                    "invalid\t2000\t1000\tserver\t1500\n",
                    returncode=1,
                )
            ),
            (True, 2000),
        )

    def test_unknown_is_neither_valid_nor_invalid(self):
        self.assertEqual(
            midway_osd.midway_status(
                self.runner(
                    "unknown\t2000\t1000\tnetwork\n",
                    returncode=2,
                )
            ),
            (None, 2000),
        )

    def test_checker_errors_cannot_create_a_session_warning(self):
        self.assertEqual(
            midway_osd.midway_status(self.runner("wat\n")),
            (None, None),
        )
        self.assertEqual(
            midway_osd.midway_status(self.runner("", error=OSError("missing"))),
            (None, None),
        )
        self.assertEqual(
            midway_osd.midway_status(self.runner("missing\t0\t0\tlocal\t0\n", returncode=2)),
            (None, None),
        )

    def test_unreadable_remote_checker_preserves_state(self):
        def missing(*_args, **_kwargs):
            raise FileNotFoundError("missing remote checker")

        self.assertEqual(midway_osd.midway_status(missing, remote=True), (None, None))

    def test_remote_letter_uses_estimated_midway_expiry(self):
        for state, reason, code, show_letter in (
            ("valid", "server", 0, False),
            ("invalid", "aea-cookie", 1, False),
            ("expired", "local", 1, True),
        ):
            record = f"{state}\t1500\t1000\t{reason}\t1200\testimated\n"
            run = Mock(return_value=subprocess.CompletedProcess([], code, stdout=record))
            self.assertEqual(midway_osd.midway_status(run, remote=True), (show_letter, 1500))


class IndicatorTest(unittest.TestCase):
    def indicator_with_events(self, *, remote_enabled=True):
        events = []
        indicator = midway_osd.MidwayIndicator(
            events.append, lambda: events.append("hide"), remote_enabled=remote_enabled,
        )
        return indicator, events

    def test_invalid_reasserts_display_and_unknown_preserves_state(self):
        indicator, events = self.indicator_with_events(remote_enabled=False)
        indicator.observe(False)
        indicator.observe(True)
        indicator.observe(True)
        indicator.observe(None)
        indicator.observe(False)
        indicator.observe(False)

        self.assertEqual(events, [("warning", "warning"), ("warning", "warning"), "hide"])

    def test_health_check_recovers_a_lost_invalid_display(self):
        indicator, events = self.indicator_with_events()
        indicator.observe(False, True)
        indicator.observe(None, None)
        indicator.ensure_display()

        self.assertEqual(events, [("healthy", "warning"), ("healthy", "warning")])

    def test_host_letters_follow_independent_observations(self):
        indicator, events = self.indicator_with_events()
        indicator.observe(False, False)
        indicator.observe(True, None)
        indicator.observe(None, True)
        indicator.observe(False, None)
        indicator.ensure_display()
        indicator.observe(None, False)
        self.assertEqual(events, [
            ("warning", "healthy"), ("warning", "warning"),
            ("healthy", "warning"), ("healthy", "warning"), "hide",
        ])

    def test_cold_unknown_appears_only_beside_a_warning(self):
        for healthy, failure, expected in (
            ((False, None), (True, None), ("warning", "unknown")),
            ((None, False), (None, True), ("unknown", "warning")),
        ):
            with self.subTest(failure=failure):
                indicator, events = self.indicator_with_events()
                indicator.observe(None, None)
                indicator.observe(*healthy)
                indicator.ensure_display()
                indicator.observe(*failure)
                indicator.observe(None, None)
                indicator.observe(False, False)
                indicator.ensure_display()
                self.assertEqual(events, [expected, "hide"])

    def test_first_healthy_report_recolors_a_visible_unknown(self):
        indicator, events = self.indicator_with_events()
        indicator.observe(None, True)
        indicator.observe(False, None)
        indicator.observe(None, True)
        indicator.observe(None, False)
        self.assertEqual(events, [
            ("unknown", "warning"), ("healthy", "warning"),
            ("healthy", "warning"), "hide",
        ])


class ChildSupervisionTest(unittest.TestCase):
    def test_color_change_replaces_the_renderer(self):
        renderers = [Mock(), Mock(), Mock()]
        for renderer in renderers:
            renderer.poll.return_value = None
        with (
            patch.object(midway_osd, "_child_process", None),
            patch.object(midway_osd, "_child_states", None),
            patch.object(midway_osd.subprocess, "Popen", side_effect=renderers) as popen,
        ):
            midway_osd.show(("warning", "unknown"))
            midway_osd.show(("warning", "unknown"))
            midway_osd.show(("warning", "healthy"))
            midway_osd.show()
            self.assertEqual(
                [call.args[0][2:] for call in popen.call_args_list],
                [
                    ["--once", "--states", "warning", "unknown"],
                    ["--once", "--states", "warning", "healthy"],
                    ["--once"],
                ],
            )
            for renderer in renderers[:2]:
                renderer.terminate.assert_called_once()
                renderer.wait.assert_called_once()

    def test_reaped_child_is_reported_as_not_running(self):
        original_child_process = midway_osd._child_process
        midway_osd._child_process = types.SimpleNamespace(poll=lambda: 0)
        try:
            self.assertFalse(midway_osd._child_is_running())
            self.assertIsNone(midway_osd._child_process)
        finally:
            midway_osd._child_process = original_child_process

    def test_show_starts_one_fresh_renderer_process(self):
        calls = []
        process = types.SimpleNamespace(poll=lambda: None)
        original_popen = midway_osd.subprocess.Popen
        original_child_process = midway_osd._child_process
        midway_osd._child_process = None

        def popen(args, **kwargs):
            calls.append((args, kwargs))
            return process

        midway_osd.subprocess.Popen = popen
        try:
            midway_osd.show()
            midway_osd.show()
        finally:
            midway_osd.subprocess.Popen = original_popen
            midway_osd._child_process = original_child_process

        self.assertEqual(len(calls), 1)
        self.assertEqual(
            calls[0][0],
            [
                midway_osd.sys.executable,
                str(pathlib.Path(midway_osd.__file__).resolve()),
                "--once",
            ],
        )
        self.assertIs(calls[0][1]["stdin"], subprocess.DEVNULL)


class StyleTest(unittest.TestCase):
    def assert_letter_colors(self, style, workstation, electra):
        self.assertIsNone(getattr(style, "image_layer", None))
        self.assertEqual(
            style.image_stylesheet,
            f"#M {{ fill: {workstation}; }}\n#W {{ fill: {electra}; }}".encode("ascii"),
        )

    def test_restored_asset_and_geometry(self):
        style = midway_osd._style_for(("warning", "healthy"))
        self.assertTrue(style.image_file.endswith("mw.svg"))
        self.assertTrue(pathlib.Path(style.image_file).exists())
        self.assertEqual(style.fill_alpha, 0.5)
        self.assertEqual(style.height_mm, 42.0)
        self.assertAlmostEqual(style.width_mm / style.height_mm, 939 / 481, 2)
        self.assertEqual(style.offset_x_mm, -62.0)
        self.assertEqual(style.offset_y_mm, 14.0)

    def test_once_shows_both_letters_with_host_colors(self):
        for flags, workstation, electra in (
            ([], "#B40000", "#B40000"),
            (["--letter", "M"], "#B40000", "#50fa7b"),
            (["--letter", "W"], "#50fa7b", "#B40000"),
            (["--states", "unknown", "warning"], "#ff79c6", "#B40000"),
            (["--states", "warning", "unknown"], "#B40000", "#ff79c6"),
        ):
            with (
                self.subTest(flags=flags),
                patch.dict(os.environ, {"DISPLAY": ":test"}),
                patch.object(sys, "argv", ["midway-osd", "--once", *flags]),
                patch.object(midway_osd, "display_on_all_monitors") as display,
            ):
                self.assertEqual(midway_osd.main(), 0)
                (text, duration, style), options = display.call_args
                self.assertEqual((text, duration), ("MW", midway_osd.FOREVER_SEC))
                self.assertEqual(options["resource_name"], "midway-osd")
                self.assertTrue(options["follow_monitor_changes"])
                self.assert_letter_colors(style, workstation, electra)

    def test_offline_render(self):
        with tempfile.TemporaryDirectory() as directory:
            output = pathlib.Path(directory) / "midway.png"
            with (
                patch.object(sys, "argv", ["midway-osd", "--render-png", str(output), "--letter", "W"]),
                patch.object(midway_osd, "render_surface", return_value=FakeSurface()) as render,
            ):
                self.assertEqual(midway_osd.main(), 0)
            (text, width, height, style), options = render.call_args
            self.assertEqual((text, width, height), ("MW", 1920, 1200))
            self.assertEqual(options["monitor_mm"], (518, 324))
            self.assert_letter_colors(style, "#50fa7b", "#B40000")
            self.assertEqual(output.read_bytes()[:8], b"\x89PNG\r\n\x1a\n")


if __name__ == "__main__":
    unittest.main()
