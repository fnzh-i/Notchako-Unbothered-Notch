"""Developer-only command gates. No app build, signing, launch or live data.

The shell cases execute the actual verifier's command-string gate against
synthetic strings output. They are unit coverage for that gate, not a signed
bundle verification; release binaries are verified separately.
"""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "Sources" / "Notchako"
FLAGS = ("--charging-lab", "--motion-lab", "--snapshot", "--store-screenshots")


class DevToolsIsolationChecks(unittest.TestCase):
    def test_entire_developer_tool_sources_are_debug_conditional(self):
        for name in ("MotionLab.swift", "StoreShots.swift", "ChargingLab.swift"):
            with self.subTest(name=name):
                text = (SOURCES / name).read_text().strip()
                self.assertTrue(text.startswith("#if DEBUG\n"))
                self.assertTrue(text.endswith("\n#endif"))
        main = (SOURCES / "main.swift").read_text()
        matches = re.findall(r"#if DEBUG\s+(.*?)\s+#endif", main, re.DOTALL)
        self.assertTrue(any("DevTools.runIfRequested()" in block for block in matches))
        self.assertEqual(main.count("DevTools.runIfRequested()"), 1)

    def test_debug_dispatch_precedes_live_model_and_capture_start(self):
        main = (SOURCES / "main.swift").read_text()
        self.assertRegex(main, r"private lazy var model\s*=\s*NotchModel")
        gate = main.index("if DevTools.runIfRequested() { return }")
        for live_action in ("liveSessionStarted = true", "model.prefs.applySounds()",
                            "model.extensions.start()", "battery.start()", "captureLifecycle.start",
                            "model.startMusic()", "DirectUpdater.shared.startConfigured()"):
            with self.subTest(action=live_action):
                self.assertGreater(main.index(live_action), gate)
        terminate = main[main.index("func applicationWillTerminate"): ]
        self.assertLess(terminate.index("liveSessionStarted"), terminate.index("model.camera.stop()"))

    def test_fixture_factory_constructs_explicit_dependencies(self):
        source = (SOURCES / "MotionLab.swift").read_text()
        factory = source.split("static func fixtureModel(", 1)[1].split("static func clearFixtures()", 1)[0]
        self.assertIn("fixtureDefaults(label)", factory)
        self.assertIn("fixtureShelf(store: store)", factory)
        self.assertIn("InertExtensionBackend()", factory)
        self.assertIn("ExtensionPreferenceStore(defaults: store)", factory)
        self.assertIn("reveal: { _ in }, openURL: { _ in }", factory)
        self.assertGreaterEqual(factory.count("shelf: isolatedShelf"), 2)
        self.assertGreaterEqual(factory.count("layouts: freshLayouts()"), 2)
        self.assertNotIn(".shared", factory)
        self.assertNotIn(".start()", factory)
        self.assertLess(factory.index("model.isSnapshot = true"), factory.index("return model"))

    def test_direct_conflict_gate_is_skipped_only_by_recognized_debug_requests(self):
        main = (SOURCES / "main.swift").read_text()
        preflight = main.split("let delegate = AppDelegate()", 1)[0]
        self.assertRegex(preflight, r"#if DIRECT_DISTRIBUTION\s+#if DEBUG")
        self.assertIn("DevTools.request(in: Array(CommandLine.arguments.dropFirst())) != nil", preflight)
        self.assertRegex(preflight, r"if !developerRequest\s*\{\s*guard DirectEditionLaunch.canLaunch\(\)")
        self.assertRegex(preflight, r"#else\s+guard DirectEditionLaunch.canLaunch\(\) else \{ exit\(0\) \}")
        developer_tools = (SOURCES / "MotionLab.swift").read_text()
        self.assertRegex(developer_tools, r"case \.invalid:\s*FileHandle.standardError.write[^\n]*\n\s*exit\(2\)")

    def test_snapshot_audio_and_camera_paths_guard_actual_capture_boundaries(self):
        model = (SOURCES / "NotchModel.swift").read_text()
        audio = model.split("private func updateAudioTap()", 1)[1].split("func showPeek(", 1)[0]
        self.assertRegex(model, r"capturePresentationAllowed:\s*Bool\s*\{\s*captureAvailability.isAllowed\s*&&\s*!isSnapshot")
        self.assertRegex(audio, r"audioLevels.setActive\(\s*capturePresentationAllowed\s*&&")
        levels = model.split("func visualizerLevels(at", 1)[1].split("func visualizerAppeared()", 1)[0]
        self.assertRegex(levels, r"if !isSnapshot && prefs.visualizerMode == \.live")
        self.assertIn("SyntheticLevels.levels(at: date)", levels)
        view = (SOURCES / "NotchView.swift").read_text()
        self.assertNotIn("camera.start()", view)
        self.assertNotIn("camera.stop()", view)
        self.assertEqual(view.count("model.mirrorPresentationAppeared(request: request"), 2)
        self.assertEqual(view.count("model.mirrorPresentationDisappeared(request: request"), 2)
        start = model.split("func mirrorPresentationAppeared(", 1)[1].split("func mirrorPresentationDisappeared(", 1)[0]
        self.assertIn("guard capturePresentationAllowed", start)
        self.assertIn("request == pendingMirrorStart", start)
        self.assertLess(start.index("pendingMirrorStart = nil"), start.index("camera.start()"))

    def test_real_release_scan_refuses_each_developer_flag_but_allows_debug(self):
        verifier = (ROOT / "scripts" / "verify-distribution.sh").read_text()
        # Extract and execute the production gate itself, not a rewritten
        # regex that could silently diverge from the actual verifier.
        gate = re.search(r"^if \[\[ .*? \]\] && grep .*?\$TMP/strings\.txt.*?; then\n"
                         r"\s+fail \"Developer-only command present in release executable\"\nfi$",
                         verifier, re.MULTILINE)
        self.assertIsNotNone(gate, "Production developer-command gate must exist")
        script = 'set -euo pipefail\nMODE="$1"\nTMP="$2"\nfail() { echo "$*" >&2; exit 1; }\n' + gate.group(0)
        with tempfile.TemporaryDirectory(prefix="notchako-dev-gate-") as root:
            strings = Path(root) / "strings.txt"
            def run(mode, content):
                strings.write_text(content)
                return subprocess.run(["bash", "-c", script, "gate", mode, root],
                                      capture_output=True, text=True, timeout=5)
            self.assertEqual(run("release", "Preview Charging Animation\n").returncode, 0)
            for flag in FLAGS:
                for mode in ("release", "debug"):
                    with self.subTest(flag=flag, mode=mode):
                        result = run(mode, f"normal\n{flag}\n")
                        if mode == "release":
                            self.assertEqual(result.returncode, 1, result.stderr)
                            self.assertIn("Developer-only command", result.stderr)
                        else:
                            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
