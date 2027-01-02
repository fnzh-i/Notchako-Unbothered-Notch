"""Packaging script and edition configuration checks.

Nothing here builds Notchako, uploads or launches anything. The verifier cases
compile a tiny stand-in executable and sign it ad-hoc in a temporary folder.
"""
import os
import hashlib
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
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
# The shipped security metadata must stay unchanged in this refactor.
UNCHANGED = {"Support/AppStore/Notchako.entitlements": "cb5a0de4d97571d9294496e2202e42d9983b35184f1dd6c1f7f27dd2cdca33bb",
             "Support/AppStore/PrivacyInfo.xcprivacy": "05d9004b6f20c352b6d3154861bdf9a177d25848830afbf6c7f3e26530b96818"}
SHIPPED_PRIVACY = "Support/AppStore/PrivacyInfo.xcprivacy"
COMPANIONS_PRIVACY = "Support/AppStore-Companions/PrivacyInfo.xcprivacy"
# Extra linker flags that would change the recorded SDK version; no script may use them.
SDK_FLAG = "-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc \"$SDK\""
SIGNING_VARIABLES = {"DIRECT_SIGN_IDENTITY", "APPSTORE_COMPANIONS_SIGN_IDENTITY", "TEAM_ID", "NOTCHAKO_BUILD_ROOT",
                     "APP_IDENTITY", "INSTALLER_IDENTITY", "PROFILE", "API_KEY", "API_ISSUER",
                     "NOTCHAKO_DIRECT_UPDATER_INFO_PLIST", "NOTCHAKO_UPDATE_FEED_URL", "NOTCHAKO_UPDATE_PUBLIC_KEY"}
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
                   if key not in SIGNING_VARIABLES | {"NOTCHAKO_EXTENSIONKIT_URL", "NOTCHAKO_EXTENSIONKIT_REVISION", "NOTCHAKO_EXTENSIONKIT_PATH"}}
    # A case that gets past the option checks by mistake stops at the missing SDK
    # (status 1) and, should it get further, writes into a throwaway folder.
    with tempfile.TemporaryDirectory(prefix="notchako-script-tests-") as directory:
        scratch = Path(directory)
        environment["NOTCHAKO_EXTENSIONKIT_PATH"] = str(scratch / "no-sdk")
        environment["NOTCHAKO_BUILD_ROOT"] = str(scratch / "build")
        # A successful preflight can now reach the reviewed default SDK. Do
        # not compile or sign in an argument test: intercept the first build.
        stub = scratch / "swift"
        stub.write_text('#!/bin/sh\nprintf "synthetic swift build boundary\\n" >&2\nexit 71\n')
        stub.chmod(0o755)
        environment["PATH"] = str(scratch) + os.pathsep + os.environ.get("PATH", "")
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
        for word in ["adapter", "mediaremote"]:
            self.assertNotIn(word.lower(), source.lower())
        self.assertIn('SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"', source)
        self.assertIn('verify-tree "$SPARKLE"', source)
        self.assertIn('Sparkle archive checksum mismatch', source)

    def test_partial_or_nonrelease_updater_configuration_refused_before_network(self):
        self.assertEqual(run_script("direct.sh", NOTCHAKO_UPDATE_PUBLIC_KEY="placeholder").returncode, 2)
        self.assertEqual(run_script("direct.sh", NOTCHAKO_UPDATE_FEED_URL="https://example.invalid/appcast.xml").returncode, 2)
        self.assertEqual(run_script("direct.sh", "--debug", NOTCHAKO_UPDATE_PUBLIC_KEY="placeholder",
                                    NOTCHAKO_UPDATE_FEED_URL="https://example.invalid/appcast.xml").returncode, 2)

    def test_direct_script_adds_the_app_group_to_a_copy_only(self):
        source = (SCRIPTS / "direct.sh").read_text()
        self.assertIn("com.apple.security.application-groups", source)
        self.assertIn(".dev.fnsh.notchako", source)
        for line in source.splitlines():
            if "Configuration/Direct.entitlements" in line and not line.lstrip().startswith("#"):
                self.assertTrue(line.lstrip().startswith("cp "), line)

    def test_shipped_security_metadata_matches_audited_baseline(self):
        for path, expected in UNCHANGED.items():
            with self.subTest(path=path):
                self.assertEqual(hashlib.sha256((ROOT / path).read_bytes()).hexdigest(), expected)

    def test_public_appstore_is_build_only(self):
        source = (SCRIPTS / "appstore.sh").read_text()
        for token in ["altool", "notarytool", "--upload", "API_KEY", "API_ISSUER",
                      "notchako.env", "source ", "Set :CFBundleVersion"]:
            self.assertNotIn(token, source)
        self.assertEqual(source.count("NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=0 swift build"), 2)
        self.assertGreaterEqual(source.count('scripts/verify-distribution.sh appstore "$APP"'), 2)
        self.assertIn('scripts/verify-distribution.sh appstore "$APP" --release "$TEAM_ID"', source)
        self.assertIn('pkgutil --check-signature', source)
        self.assertIn('scripts/verify-distribution.sh appstore "$PACKAGED" --release "$TEAM_ID"', source)
        self.assertNotIn('xattr -rl "$CHECK" |', source)
        self.assertLess(source.index('scripts/verify-distribution.sh appstore "$APP"'), source.index("productbuild"))
        for arg in ["--upload", "--help", "unexpected"]:
            result = subprocess.run(["bash", str(SCRIPTS / "appstore.sh"), arg],
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)

    def test_build_selection_cannot_inherit_wrong_edition(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fake_swift = root / "swift"
            fake_swift.write_text('#!/bin/bash\nprintf "%s:%s\\n" "$NOTCHAKO_EDITION" "$NOTCHAKO_APPSTORE_COMPANIONS" >> "$MOCK_TRACE"\nif [[ "$NOTCHAKO_EDITION" == legacy || "$*" == *--show-bin-path* ]]; then exit 73; fi\nexit 0\n')
            fake_swift.chmod(0o700)
            (root / ".appstoreconnect").mkdir()
            (root / ".appstoreconnect" / "notchako.env").write_text("exit 98\n")
            kit = root / "Kit"; kit.mkdir(); (kit / "Package.swift").write_text("// fake; not compiled")
            env = {k: v for k, v in os.environ.items() if k not in SIGNING_VARIABLES |
                   {"NOTCHAKO_EXTENSIONKIT_URL", "NOTCHAKO_EXTENSIONKIT_REVISION"}}
            trace = root / "trace"
            env.update(HOME=directory, PATH=f"{directory}:{os.environ['PATH']}",
                       NOTCHAKO_EDITION="direct", NOTCHAKO_APPSTORE_COMPANIONS="1",
                       NOTCHAKO_BUILD_ROOT=str(root / "build"), NOTCHAKO_EXTENSIONKIT_PATH=str(kit),
                       MOCK_TRACE=str(trace))
            for filename, expected, count in [("appstore.sh", "appstore:0", 2), ("bundle.sh", "legacy:0", 1),
                                              ("direct.sh", "direct:0", 2), ("appstore-companions.sh", "appstore:1", 2)]:
                with self.subTest(filename=filename):
                    trace.write_text("")
                    result = subprocess.run(["bash", str(SCRIPTS / filename)], cwd=ROOT, env=env,
                                            capture_output=True, text=True, timeout=7)
                    self.assertEqual(result.returncode, 73, result.stdout + result.stderr)
                    self.assertEqual(trace.read_text().splitlines(), [expected] * count)
                    self.assertFalse(any((root / "build").rglob("*.lock")))

    def test_store_signing_preflight_rejects_partial_or_wrong_identity(self):
        for env in [
            {"TEAM_ID": "ABCDE12345"},
            {"TEAM_ID": "ABCDE12345", "PROFILE": "/nonexistent/profile",
             "APP_IDENTITY": "Developer ID Application: Example (ABCDE12345)",
             "INSTALLER_IDENTITY": "Mac Installer Distribution: Example (ABCDE12345)"},
            {"TEAM_ID": "ABCDE12345", "PROFILE": "/nonexistent/profile",
             "APP_IDENTITY": "Apple Distribution: Example (ZYXWV98765)",
             "INSTALLER_IDENTITY": "Mac Installer Distribution: Example (ABCDE12345)"}
        ]:
            with self.subTest(env=env):
                self.assertEqual(run_script("appstore.sh", **env).returncode, 1)

    def test_store_output_lock_preserves_previous_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            out = root / "AppStore"
            (out / ".package.lock").mkdir(parents=True)
            prior = out / "Notchako.pkg"; prior.write_bytes(b"verified fixture")
            result = run_script("appstore.sh", NOTCHAKO_BUILD_ROOT=directory)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("active", result.stderr)
            self.assertEqual(prior.read_bytes(), b"verified fixture")

    def test_archive_directory_and_linked_outputs_are_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "AppStore" / "Notchako.pkg").mkdir(parents=True)
            result = run_script("appstore.sh", NOTCHAKO_BUILD_ROOT=directory)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("regular file", result.stderr)
            kit = root / "Kit"; kit.mkdir(); (kit / "Package.swift").write_text("// mock")
            (root / "elsewhere").mkdir()
            for edition, script in [("Direct", "direct.sh"), ("AppStore-Companions", "appstore-companions.sh")]:
                (root / edition).symlink_to(root / "elsewhere", target_is_directory=True)
                result = run_script(script, "--native", NOTCHAKO_BUILD_ROOT=directory,
                                    NOTCHAKO_EXTENSIONKIT_PATH=str(kit))
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Linked", result.stderr)

    def test_private_release_directory_is_ignored(self):
        for path in [".release-private/app-store/release.sh", ".release-private/app-store/README.md",
                     "notchako.env", "arbitrary-name.p8", "custom/Notchako.app/Contents/Info.plist",
                     "custom/Notchako.pkg", "custom/Notchako.dmg", "custom/Notchako-Direct.zip", "arbitrary.key"]:
            result = subprocess.run(["git", "check-ignore", "-q", path], cwd=ROOT)
            self.assertEqual(result.returncode, 0, path)
        tracked = subprocess.check_output(["git", "ls-files", ".release-private"], cwd=ROOT, text=True)
        self.assertEqual(tracked.strip(), "")

    def test_companions_script_never_uploads(self):
        source = (SCRIPTS / "appstore-companions.sh").read_text()
        for word in ["altool", "notarytool", "productbuild", "--upload", "appstoreconnect", "provisionprofile"]:
            self.assertNotIn(word, source)
        # Ad-hoc unless a certificate is named, and never with a secure timestamp (nothing is submitted).
        self.assertIn('IDENTITY="${APPSTORE_COMPANIONS_SIGN_IDENTITY:--}"', source)
        self.assertIn('--sign "$IDENTITY"', source)
        self.assertNotIn("--timestamp", source)
        self.assertIn("NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift build", source)
        self.assertIn("Configuration/AppStore-Companions-Info.plist", source)
        self.assertIn("Configuration/AppStore-Companions.entitlements", source)
        self.assertIn("App Review", source.split("set -euo pipefail")[0])

    def test_companions_script_copies_its_own_privacy_manifest(self):
        source = (SCRIPTS / "appstore-companions.sh").read_text()
        self.assertIn(f"PRIVACY={COMPANIONS_PRIVACY}", source)
        self.assertIn('cp "$PRIVACY" "$APP/Contents/Resources/PrivacyInfo.xcprivacy"', source)
        self.assertNotIn(SHIPPED_PRIVACY, source)

    def test_companions_script_strips_before_signing(self):
        lines = [line.strip() for line in (SCRIPTS / "appstore-companions.sh").read_text().splitlines()]
        strip = lines.index('strip -x "$APP/Contents/MacOS/Notchako"')
        copy = lines.index('cp "$BIN" "$APP/Contents/MacOS/Notchako"')
        sign = next(i for i, line in enumerate(lines) if line.startswith("codesign --force"))
        self.assertLess(copy, strip)
        self.assertLess(strip, sign)

    def test_companions_script_adds_the_app_group_to_a_copy_only(self):
        source = (SCRIPTS / "appstore-companions.sh").read_text()
        self.assertIn("Add :com.apple.security.application-groups:0 string $TEAM.dev.fnsh.notchako", source)
        self.assertIn('if [[ -n "$TEAM" ]]; then', source)
        for line in source.splitlines():
            if "Configuration/AppStore-Companions.entitlements" in line and not line.lstrip().startswith("#"):
                self.assertTrue(line.lstrip().startswith("cp "), line)
        # The group must belong to the team that really signed the app.
        self.assertIn("TeamIdentifier=", source)

    def test_extension_host_scripts_keep_the_shipped_linker_flags(self):
        # Every edition links like scripts/appstore.sh, so all of them record the
        # same SDK version and get the same system behaviour and look.
        for name in ["appstore-companions.sh", "direct.sh"]:
            with self.subTest(script=name):
                source = (SCRIPTS / name).read_text()
                self.assertNotIn("-isysroot", source)
                self.assertNotIn(SDK_FLAG, " ".join(source.split()))
                # The minimum macOS version is not touched.
                self.assertNotIn("macosx-version-min", source)
                self.assertNotIn("-target", source)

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


class CompanionsScriptArgumentTests(unittest.TestCase):
    """Each case stops before anything is built or signed."""

    def companions(self, identity, team=None):
        env = {"APPSTORE_COMPANIONS_SIGN_IDENTITY": identity}
        if team is not None:
            env["TEAM_ID"] = team
        return run_script("appstore-companions.sh", **env)

    def test_only_app_store_identities_are_accepted(self):
        for identity in ["Developer ID Application: Example (ABCDE12345)", "Example (ABCDE12345)",
                         "Mac Installer Distribution: Example (ABCDE12345)"]:
            with self.subTest(identity=identity):
                self.assertEqual(self.companions(identity).returncode, 2)

    def test_team_id_must_match_a_distribution_identity(self):
        for prefix in ["Apple Distribution", "3rd Party Mac Developer Application"]:
            with self.subTest(prefix=prefix):
                result = self.companions(f"{prefix}: Example (ABCDE12345)", team="ZYXWV98765")
                self.assertEqual(result.returncode, 2)
                self.assertIn("different team", result.stderr)

    def test_team_id_must_be_ten_capital_letters_or_digits(self):
        for team in ["short", "abcde12345", "ABCDE123456"]:
            with self.subTest(team=team):
                result = self.companions("Apple Distribution: Example (ABCDE12345)", team=team)
                self.assertEqual(result.returncode, 2)
                self.assertIn("TEAM_ID", result.stderr)

    def test_development_identities_need_an_explicit_team_id(self):
        # The brackets of an Apple Development identity hold a personal ID, not the team.
        result = self.companions("Apple Development: Example (ABCDE12345)")
        self.assertEqual(result.returncode, 2)
        self.assertIn("TEAM_ID", result.stderr)

    def test_valid_identities_use_the_reviewed_default(self):
        # Synthetic swift stub proves the preflight reached compilation, not
        # that the fixture identity is a real certificate or signing occurred.
        for identity, team in [("Apple Distribution: Example (ABCDE12345)", None),
                               ("3rd Party Mac Developer Application: Example (ABCDE12345)", None),
                               ("Apple Development: Example (PERSONAL01)", "ABCDE12345"), ("-", None)]:
            with self.subTest(identity=identity):
                env = {"APPSTORE_COMPANIONS_SIGN_IDENTITY": identity, "NOTCHAKO_EXTENSIONKIT_PATH": ""}
                if team: env["TEAM_ID"] = team
                result = run_script("appstore-companions.sh", **env)
                self.assertEqual(result.returncode, 71, result.stderr)
                self.assertIn("synthetic swift build boundary", result.stderr)

    def test_sdk_overrides_are_explicit_and_signed_only_at_reviewed_pin(self):
        canonical = "https://github.com/fnzh-i/Notchako-Extensions.git"
        pin = "c4f044518268cef392fada0f763744e52a8ef535"
        for script, identity in [("direct.sh", {"DIRECT_SIGN_IDENTITY": "Developer ID Application: Example (ABCDE12345)"}),
                                 ("appstore-companions.sh", {"APPSTORE_COMPANIONS_SIGN_IDENTITY": "Apple Distribution: Example (ABCDE12345)"})]:
            with self.subTest(script=script):
                # No explicit local path or remote override: reviewed default.
                result = run_script(script, NOTCHAKO_EXTENSIONKIT_PATH="", **identity)
                self.assertEqual(result.returncode, 71, result.stderr)
                self.assertEqual(run_script(script, **identity).returncode, 2)
                result = run_script(script, NOTCHAKO_EXTENSIONKIT_PATH="", NOTCHAKO_EXTENSIONKIT_URL=canonical,
                                    NOTCHAKO_EXTENSIONKIT_REVISION=pin, **identity)
                self.assertEqual(result.returncode, 71, result.stderr)
                for revision in ["main", "0" * 40]:
                    self.assertEqual(run_script(script, NOTCHAKO_EXTENSIONKIT_PATH="", NOTCHAKO_EXTENSIONKIT_URL=canonical,
                                                NOTCHAKO_EXTENSIONKIT_REVISION=revision, **identity).returncode, 2)
                self.assertEqual(run_script(script, NOTCHAKO_EXTENSIONKIT_URL=canonical,
                                            NOTCHAKO_EXTENSIONKIT_REVISION=pin).returncode, 2)
                self.assertEqual(run_script(script, NOTCHAKO_EXTENSIONKIT_PATH="", NOTCHAKO_EXTENSIONKIT_URL=canonical).returncode, 2)
                self.assertEqual(run_script(script).returncode, 1)
                # An arbitrary full canonical revision is allowed ad-hoc only.
                result = run_script(script, NOTCHAKO_EXTENSIONKIT_PATH="", NOTCHAKO_EXTENSIONKIT_URL=canonical,
                                    NOTCHAKO_EXTENSIONKIT_REVISION="0" * 40)
                self.assertEqual(result.returncode, 71, result.stderr)


def tool(name):
    return subprocess.run(["xcrun", "--find", name], capture_output=True).returncode == 0


@unittest.skipUnless(shutil.which("codesign") and tool("clang"), "needs clang and codesign")
class VerifierTests(unittest.TestCase):
    """Runs the verifier on a tiny stand-in app, signed ad-hoc in a temporary folder."""

    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix="notchako-verify-"))

    def tearDown(self):
        shutil.rmtree(self.folder, ignore_errors=True)

    def make_app(self, edition, privacy, groups=None, source="int main(void) { return 0; }",
                 marker=None, mode="release", extra_entitlements=None, bundled_overrides=None):
        info, entitlements = {
            "appstore": ("Support/Info.plist", "Support/AppStore/Notchako.entitlements"),
            "appstore-companions": ("Configuration/AppStore-Companions-Info.plist",
                                    "Configuration/AppStore-Companions.entitlements"),
            "direct": ("Configuration/Direct-Info.plist", "Configuration/Direct.entitlements"),
        }[edition]
        app = self.folder / edition / "Notchako.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/Resources").mkdir()
        shutil.copy(ROOT / info, app / "Contents/Info.plist")
        if bundled_overrides:
            bundled = plist(info); bundled.update(bundled_overrides)
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(bundled))
        shutil.copy(ROOT / privacy, app / "Contents/Resources/PrivacyInfo.xcprivacy")
        subprocess.run(["python3", str(ROOT / "Distribution/notices.py"), "copy", edition,
                        "disabled", str(app / "Contents/Resources")], check=True)
        main = self.folder / f"{edition}.c"
        main.write_text(source)
        subprocess.run(["xcrun", "clang", "-mmacosx-version-min=15.0", "-o", str(app / "Contents/MacOS/Notchako"),
                        f"-Wl,-sectcreate,__TEXT,__info_plist,{ROOT / info}",
                        f"-Wl,-sectcreate,__TEXT,__notch_edition,{ROOT / 'Configuration/BuildMarkers' / ((marker or edition) + '.txt')}",
                        f"-Wl,-sectcreate,__TEXT,__notch_build,{ROOT / 'Configuration/BuildMarkers' / (mode + '.txt')}",
                        str(main)], check=True)
        signed = self.folder / f"{edition}.entitlements"
        values = plistlib.loads((ROOT / entitlements).read_bytes())
        if groups is not None:
            values["com.apple.security.application-groups"] = groups
        if extra_entitlements:
            values.update(extra_entitlements)
        signed.write_bytes(plistlib.dumps(values))
        subprocess.run(["codesign", "--force", "--options", "runtime", "--entitlements", str(signed),
                        "--sign", "-", str(app)], check=True, capture_output=True)
        return app

    def verify(self, edition, app, *args):
        return run_script("verify-distribution.sh", edition, str(app), *args)

    def test_companions_build_with_its_own_manifest_passes(self):
        result = self.verify("appstore-companions", self.make_app("appstore-companions", COMPANIONS_PRIVACY))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_companions_build_with_the_shipped_manifest_is_refused(self):
        result = self.verify("appstore-companions", self.make_app("appstore-companions", SHIPPED_PRIVACY))
        self.assertEqual(result.returncode, 1)
        self.assertIn("Privacy manifest", result.stderr)

    def test_companions_build_with_a_wrong_app_group_is_refused(self):
        for groups in [["ABCDE12345.dev.fnsh.other"], ["ABCDE12345.dev.fnsh.notchako", "ZYXWV98765.dev.fnsh.notchako"],
                       ["group.dev.fnsh.notchako"]]:
            with self.subTest(groups=groups):
                app = self.make_app("appstore-companions", COMPANIONS_PRIVACY, groups=groups)
                result = self.verify("appstore-companions", app)
                self.assertEqual(result.returncode, 1)
                self.assertIn("Wrong application group", result.stderr)
                shutil.rmtree(app.parent)

    def test_companion_now_playing_is_refused(self):
        source = 'const char *name = "CompanionNowPlaying";\nint main(void) { return name[0] == 0; }'
        app = self.make_app("appstore-companions", COMPANIONS_PRIVACY, source=source)
        result = self.verify("appstore-companions", app)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Now playing from a companion", result.stderr)

    def test_undeclared_required_reason_api_is_refused(self):
        uses_disk_space = "#include <sys/mount.h>\nint main(void) { struct statfs s; return statfs(\"/\", &s); }"
        result = self.verify("appstore", self.make_app("appstore", SHIPPED_PRIVACY, source=uses_disk_space))
        self.assertEqual(result.returncode, 1)
        self.assertIn("NSPrivacyAccessedAPICategoryDiskSpace", result.stderr)

    def test_store_with_wrong_marker_is_rejected(self):
        result = self.verify("appstore", self.make_app("appstore", SHIPPED_PRIVACY, marker="appstore-companions"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("marker", result.stderr)

    def test_store_extra_entitlement_is_rejected(self):
        result = self.verify("appstore", self.make_app("appstore", SHIPPED_PRIVACY,
                             extra_entitlements={"com.apple.security.get-task-allow": True}))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("entitlements", result.stderr)

    def test_store_bundle_version_mismatch_is_rejected(self):
        result = self.verify("appstore", self.make_app("appstore", SHIPPED_PRIVACY,
                             bundled_overrides={"CFBundleVersion": "999"}))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("plist", result.stderr)

    def test_store_wrong_manifest_is_rejected(self):
        result = self.verify("appstore", self.make_app("appstore", COMPANIONS_PRIVACY))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Privacy manifest", result.stderr)

    def test_private_mediaremote_symbol_is_rejected(self):
        source = 'const char *name = "MRMediaRemoteGetNowPlayingInfo"; int main(void) { return name[0] == 0; }'
        result = self.verify("appstore", self.make_app("appstore", SHIPPED_PRIVACY, source=source))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Restricted module", result.stderr)

    def test_debug_direct_requires_explicit_mode(self):
        app = self.make_app("direct", SHIPPED_PRIVACY, mode="debug")
        self.assertNotEqual(self.verify("direct", app).returncode, 0)
        result = self.verify("direct", app, "--debug")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotEqual(self.verify("direct", app, "--release", "ABCDE12345").returncode, 0)

    def test_failed_arch_scanner_is_rejected(self):
        app = self.make_app("appstore", SHIPPED_PRIVACY)
        fake = self.folder / "lipo"
        fake.write_text("#!/bin/bash\nexit 9\n")
        fake.chmod(0o700)
        result = run_script("verify-distribution.sh", "appstore", str(app),
                            PATH=f"{self.folder}:{os.environ['PATH']}")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("architectures", result.stderr)

    def test_shipped_manifest_covers_a_stand_in_shipped_app(self):
        result = self.verify("appstore", self.make_app("appstore", SHIPPED_PRIVACY))
        self.assertEqual(result.returncode, 0, result.stderr)


class ProvisioningProfileTests(unittest.TestCase):
    def test_profile_policy_fail_closed(self):
        from Distribution.validate_store_profile import validate
        import datetime
        now = datetime.datetime.now(datetime.timezone.utc)
        team = "ABCDE12345"; bundle = "dev.fnsh.notchako"
        good = {"TeamIdentifier": [team], "ExpirationDate": now + datetime.timedelta(days=1),
                "Entitlements": {"com.apple.application-identifier": team + "." + bundle,
                                 "com.apple.developer.team-identifier": team},
                "DeveloperCertificates": [b"synthetic certificate"]}
        validate(good, team, bundle, now, leaf=b"synthetic certificate")
        for change in [
            {"ExpirationDate": now}, {"TeamIdentifier": ["ZYXWV98765"]},
            {"Entitlements": {"com.apple.application-identifier": team + ".*"}},
            {"Entitlements": {**good["Entitlements"], "get-task-allow": True}},
            {"ProvisionedDevices": ["synthetic"]}, {"ProvisionsAllDevices": True},
            {"DeveloperCertificates": []}
        ]:
            with self.subTest(change=change):
                with self.assertRaises(ValueError):
                    validate({**good, **change}, team, bundle, now)
        with self.assertRaises(ValueError):
            validate(good, team, bundle, now, leaf=b"different synthetic certificate")


class PrivacyManifestTests(unittest.TestCase):
    def categories(self, path):
        manifest = plist(path)
        return {entry["NSPrivacyAccessedAPIType"]: entry["NSPrivacyAccessedAPITypeReasons"]
                for entry in manifest["NSPrivacyAccessedAPITypes"]}

    def test_companions_manifest_keeps_everything_the_shipped_one_declares(self):
        shipped, companions = plist(SHIPPED_PRIVACY), plist(COMPANIONS_PRIVACY)
        for key in ["NSPrivacyTracking", "NSPrivacyTrackingDomains", "NSPrivacyCollectedDataTypes"]:
            self.assertEqual(companions[key], shipped[key], key)
        mine = self.categories(COMPANIONS_PRIVACY)
        for category, reasons in self.categories(SHIPPED_PRIVACY).items():
            self.assertTrue(set(reasons) <= set(mine.get(category, [])), category)

    def test_companions_manifest_declares_file_dates_in_the_app_group_container(self):
        self.assertIn("C617.1", self.categories(COMPANIONS_PRIVACY)["NSPrivacyAccessedAPICategoryFileTimestamp"])

    def test_manifests_parse_with_plutil(self):
        for path in [SHIPPED_PRIVACY, COMPANIONS_PRIVACY]:
            with self.subTest(path=path):
                result = subprocess.run(["plutil", "-lint", str(ROOT / path)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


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
