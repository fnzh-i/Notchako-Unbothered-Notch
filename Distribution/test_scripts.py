"""Packaging script and edition configuration checks; builds, signs and launches nothing."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
PROJECT = ROOT / "Notchako.xcodeproj"

# The three editions the Xcode project and the verifier know about.
EDITIONS = {
    "appstore": ("AppStore", "Notchako-AppStore"),
    "appstore-companions": ("AppStore-Companions", "Notchako-AppStore-Companions"),
    "direct": ("Direct", "Notchako-Direct"),
}
# The shipped release paths must not change while the companion variants are built.
UNCHANGED = ["scripts/appstore.sh", "scripts/bundle.sh"]
# Placeholders used in comments; any other ten character team in an identity is a real one.
PLACEHOLDER_TEAMS = {"ABCDE12345"}


def plist(path):
    return plistlib.loads((ROOT / path).read_bytes())


def shell_scripts():
    return sorted(SCRIPTS.glob("*.sh"))


def text_files():
    paths = [p for p in SCRIPTS.iterdir() if p.is_file()]
    paths += [p for p in (ROOT / "Configuration").iterdir() if p.is_file()]
    paths += [p for p in PROJECT.rglob("*") if p.is_file() and "xcuserdata" not in p.parts]
    return sorted(paths)


def run_script(name, *args, **env):
    environment = {key: value for key, value in os.environ.items()
                   if key not in {"DIRECT_SIGN_IDENTITY", "TEAM_ID", "NOTCHAKO_BUILD_ROOT"}}
    environment.update(env)
    return subprocess.run(["bash", str(SCRIPTS / name), *args], cwd=ROOT, env=environment,
                          capture_output=True, text=True, timeout=60)


class DirectConfigurationTests(unittest.TestCase):
    def test_direct_info_plist_has_no_audio_capture_and_a_mirror_only_camera_reason(self):
        info = plist("Configuration/Direct-Info.plist")
        self.assertNotIn("NSAudioCaptureUsageDescription", info)
        camera = info["NSCameraUsageDescription"]
        self.assertIn("mirror", camera)
        self.assertNotIn("NotchWho", camera)
        usage = {key for key in info if key.endswith("UsageDescription")}
        self.assertEqual(usage, {"NSAppleEventsUsageDescription", "NSCalendarsFullAccessUsageDescription",
                                 "NSCalendarsUsageDescription", "NSCameraUsageDescription"})
        self.assertEqual(info["CFBundleIdentifier"], "dev.fnsh.notchako.direct")
        self.assertTrue(info["CFBundleShortVersionString"])
        self.assertTrue(info["CFBundleVersion"])

    def test_direct_entitlements_are_camera_and_apple_events_only(self):
        self.assertEqual(plist("Configuration/Direct.entitlements"), {
            "com.apple.security.device.camera": True,
            "com.apple.security.automation.apple-events": True,
        })


class ScriptTests(unittest.TestCase):
    def test_every_script_parses(self):
        for script in shell_scripts():
            with self.subTest(script=script.name):
                result = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_direct_script_no_longer_mentions_the_adapter(self):
        source = (SCRIPTS / "direct.sh").read_text()
        for word in ["adapter", "mediaremote", "Frameworks"]:
            self.assertNotIn(word.lower(), source.lower())

    def test_direct_script_adds_the_app_group_to_a_copy_only(self):
        source = (SCRIPTS / "direct.sh").read_text()
        self.assertIn("com.apple.security.application-groups", source)
        self.assertIn(".dev.fnsh.notchako", source)
        for line in source.splitlines():
            if "Configuration/Direct.entitlements" in line and not line.lstrip().startswith("#"):
                self.assertTrue(line.lstrip().startswith("cp "), line)

    def test_shipped_release_scripts_match_the_last_commit(self):
        for path in UNCHANGED:
            with self.subTest(path=path):
                committed = subprocess.run(["git", "-C", str(ROOT), "show", f"HEAD:{path}"], capture_output=True)
                if committed.returncode != 0:
                    self.skipTest("git history is not available")
                self.assertEqual((ROOT / path).read_bytes(), committed.stdout)

    def test_companions_script_never_uploads(self):
        source = (SCRIPTS / "appstore-companions.sh").read_text()
        for word in ["altool", "notarytool", "productbuild", "--upload", "appstoreconnect", "provisionprofile"]:
            self.assertNotIn(word, source)
        self.assertIn("--sign -", source)
        self.assertIn("NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build", source)
        self.assertIn("Configuration/AppStore-Companions-Info.plist", source)
        self.assertIn("Configuration/AppStore-Companions.entitlements", source)
        self.assertIn("App Review", source.split("set -euo pipefail")[0])

    def test_verifier_is_read_only(self):
        source = (SCRIPTS / "verify-distribution.sh").read_text()
        for word in ["codesign --force", "--sign", "altool", "notarytool", "xcrun", "launchctl"]:
            self.assertNotIn(word, source)
        self.assertFalse(re.search(r"^\s*open\s", source, re.MULTILINE))
        for edition in EDITIONS:
            self.assertIn(edition, source)

    def test_no_absolute_home_paths(self):
        for path in text_files():
            with self.subTest(path=str(path.relative_to(ROOT))):
                text = path.read_text(errors="replace")
                self.assertIsNone(re.search(r"/Users/|/home/|/var/folders/", text))

    def test_no_signing_identity(self):
        named = re.compile(r"(?:Developer ID Application|Developer ID Installer|Apple Development|Apple Distribution"
                           r"|3rd Party Mac Developer \w+|Mac Installer Distribution|Mac Developer)"
                           r":[^\n\"]*\(([A-Z0-9]{10})\)")
        for path in text_files():
            with self.subTest(path=str(path.relative_to(ROOT))):
                text = path.read_text(errors="replace")
                self.assertIsNone(re.search(r"\b[0-9A-F]{40}\b", text), "certificate hash")
                for team in named.findall(text):
                    self.assertIn(team, PLACEHOLDER_TEAMS)


class DirectScriptArgumentTests(unittest.TestCase):
    """Each case stops before anything is built or signed."""

    def test_unknown_option_is_refused(self):
        self.assertEqual(run_script("direct.sh", "--upload").returncode, 2)
        self.assertEqual(run_script("appstore-companions.sh", "--upload").returncode, 2)

    def test_only_developer_id_identities_are_accepted(self):
        result = run_script("direct.sh", DIRECT_SIGN_IDENTITY="Apple Development: Example (ABCDE12345)")
        self.assertEqual(result.returncode, 2)

    def test_team_id_is_required_with_a_developer_id(self):
        result = run_script("direct.sh", DIRECT_SIGN_IDENTITY="Developer ID Application: Example")
        self.assertEqual(result.returncode, 2)
        self.assertIn("TEAM_ID", result.stderr)

    def test_team_id_must_match_the_identity(self):
        result = run_script("direct.sh", DIRECT_SIGN_IDENTITY="Developer ID Application: Example (ABCDE12345)",
                            TEAM_ID="ZYXWV98765")
        self.assertEqual(result.returncode, 2)
        result = run_script("direct.sh", DIRECT_SIGN_IDENTITY="Developer ID Application: Example (ABCDE12345)",
                            TEAM_ID="short")
        self.assertEqual(result.returncode, 2)

    def test_debug_builds_are_never_signed_with_a_developer_id(self):
        result = run_script("direct.sh", "--debug",
                            DIRECT_SIGN_IDENTITY="Developer ID Application: Example (ABCDE12345)")
        self.assertEqual(result.returncode, 2)

    def test_verifier_refuses_unknown_editions(self):
        self.assertEqual(run_script("verify-distribution.sh", "github", str(ROOT)).returncode, 2)


class XcodeTests(unittest.TestCase):
    def test_each_edition_has_an_xcconfig_configurations_and_a_shared_scheme(self):
        project = (PROJECT / "project.pbxproj").read_text()
        for edition, (suffix, scheme) in EDITIONS.items():
            with self.subTest(edition=edition):
                xcconfig = (ROOT / f"Configuration/{suffix}.xcconfig").read_text()
                self.assertIn(f"NOTCHAKO_EDITION = {edition}\n", xcconfig)
                self.assertIn(f"Configuration/{suffix}.xcconfig", project)
                for configuration in [f"Debug-{suffix}", f"Release-{suffix}"]:
                    # One configuration for the project and one for the target.
                    self.assertEqual(project.count(f'name = "{configuration}";') + project.count(f"name = {configuration};"), 2)
                path = PROJECT / f"xcshareddata/xcschemes/{scheme}.xcscheme"
                text = path.read_text()
                self.assertIn(f'buildConfiguration="Debug-{suffix}"', text)
                self.assertIn(f'buildConfiguration="Release-{suffix}"', text)

    def test_xcode_build_script_knows_every_edition(self):
        source = (SCRIPTS / "xcode-build.sh").read_text()
        for edition in EDITIONS:
            self.assertIn(edition, source)
        self.assertEqual(run_script("xcode-build.sh", "github", "Debug").returncode, 2)
        self.assertEqual(run_script("xcode-build.sh", "direct", "Profile").returncode, 2)


if __name__ == "__main__":
    unittest.main()
