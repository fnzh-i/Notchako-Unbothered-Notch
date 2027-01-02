"""Build-graph regression checks; no camera, signing credentials, or upload needed."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
# Keeps Swift Package Manager's scratch files out of the repository.
SCRATCH_DIRECTORY = tempfile.TemporaryDirectory(prefix="notchako-configuration-")
SCRATCH = SCRATCH_DIRECTORY.name

# The four build variants: (NOTCHAKO_EDITION, NOTCHAKO_APPSTORE_COMPANIONS).
LEGACY = ("legacy", None)
APPSTORE = ("appstore", None)
COMPANIONS = ("appstore", "1")
DIRECT = ("direct", None)
VARIANTS = [LEGACY, APPSTORE, COMPANIONS, DIRECT]
EXTENSION_HOSTS = [COMPANIONS, DIRECT]
SDK_URL = "https://github.com/fnzh-i/Notchako-Extensions.git"
SDK_REVISION = "c4f044518268cef392fada0f763744e52a8ef535"

KIT_ENVIRONMENT = ["NOTCHAKO_APPSTORE_COMPANIONS", "NOTCHAKO_EXTENSIONKIT_PATH",
                   "NOTCHAKO_EXTENSIONKIT_URL", "NOTCHAKO_EXTENSIONKIT_REVISION", "NOTCHAKO_DIRECT_UPDATER_INFO_PLIST"]


def environment(variant, **extra):
    edition, companions = variant
    env = {key: value for key, value in os.environ.items() if key not in KIT_ENVIRONMENT + ["NOTCHAKO_EDITION"]}
    if edition != "legacy":
        env["NOTCHAKO_EDITION"] = edition
    if companions:
        env["NOTCHAKO_APPSTORE_COMPANIONS"] = companions
    env.update(extra)
    return env


def dump(variant, **extra):
    return subprocess.run(
        ["swift", "package", "--disable-sandbox", "--scratch-path", SCRATCH, "dump-package"],
        cwd=ROOT, env=environment(variant, **extra), capture_output=True, text=True,
    )


def package(variant, **extra):
    result = dump(variant, **extra)
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    return json.loads(result.stdout)


def graph(variant, **extra):
    return {target["name"]: target for target in package(variant, **extra)["targets"]}


def defines(target):
    return {setting["kind"]["define"]["_0"] for setting in target.get("settings", []) if "define" in setting["kind"]}


def linker_flags(target):
    flags = []
    for setting in target.get("settings", []):
        if setting["tool"] == "linker" and "unsafeFlags" in setting["kind"]:
            flags += setting["kind"]["unsafeFlags"]["_0"]
    return flags


def products(target):
    return {dependency["product"][0] for dependency in target["dependencies"] if "product" in dependency}


def plist(path):
    return plistlib.loads((ROOT / path).read_bytes())


class DistributionConfigurationTests(unittest.TestCase):
    def test_no_variant_contains_the_in_process_notchwho_module(self):
        for variant in VARIANTS:
            with self.subTest(variant=variant):
                targets = graph(variant)
                self.assertNotIn("NotchWho", targets)
                self.assertNotIn("NotchWhoTests", targets)
                for target in targets.values():
                    by_name = [d["byName"][0] for d in target["dependencies"] if "byName" in d]
                    self.assertNotIn("NotchWho", by_name)

    def test_retired_in_process_notchwho_files_are_gone(self):
        # NotchWho is a companion app now; the old in-process sources, tests and
        # docs live on in the Notchako-Extensions repository.
        for path in ["Sources/NotchWho", "Tests/NotchWhoTests", "Sources/Notchako/NotchWhoSettings.swift",
                     "Sources/Notchako/NotchWhoEnrollmentView.swift"]:
            with self.subTest(path=path):
                self.assertFalse((ROOT / path).exists())
        self.assertEqual(sorted((ROOT / "docs").glob("notchwho-*.md")), [])
        self.assertNotIn("NotchWhoSettings", (ROOT / "Package.swift").read_text())

    def test_edition_conditions(self):
        expected = {
            LEGACY: set(),
            APPSTORE: {"APPSTORE", "APP_STORE"},
            COMPANIONS: {"APPSTORE", "APP_STORE", "EXTENSION_HOST"},
            DIRECT: {"DIRECT_DISTRIBUTION", "EXTENSION_HOST", "NOTCHWHO_EXTENSION"},
        }
        for variant, conditions in expected.items():
            with self.subTest(variant=variant):
                targets = graph(variant)
                self.assertEqual(defines(targets["Notchako"]), conditions)
                self.assertEqual(defines(targets["NotchakoTests"]), conditions)

    def test_only_extension_hosts_depend_on_the_kit(self):
        for variant in [LEGACY, APPSTORE]:
            with self.subTest(variant=variant):
                description = package(variant)
                self.assertEqual(description["dependencies"], [])
                targets = {t["name"]: t for t in description["targets"]}
                self.assertEqual(products(targets["Notchako"]), set())
                self.assertEqual(products(targets["NotchakoTests"]), set())
        expected = {
            COMPANIONS: {"NotchakoExtensionKit", "NotchakoExtensionRuntime", "BrowserLiveAudioContract"},
            DIRECT: {"NotchakoExtensionKit", "NotchakoExtensionRuntime", "BrowserLiveAudioContract", "NotchWhoContract"},
        }
        for variant, kit_products in expected.items():
            with self.subTest(variant=variant):
                description = package(variant)
                (dependency,) = description["dependencies"]
                (remote,) = dependency["sourceControl"]
                self.assertEqual(remote["location"], {"remote": [{"urlString": SDK_URL}]})
                self.assertEqual(remote["requirement"], {"revision": [SDK_REVISION]})
                targets = {t["name"]: t for t in description["targets"]}
                # Exactly these, and nothing else from the kit.
                self.assertEqual(products(targets["Notchako"]), kit_products)
                self.assertEqual(products(targets["NotchakoTests"]), kit_products)

    def test_runtime_only_in_extension_hosts(self):
        for variant in VARIANTS:
            with self.subTest(variant=variant):
                targets = graph(variant)
                linked = products(targets["Notchako"]) | products(targets["NotchakoTests"])
                self.assertEqual("NotchakoExtensionRuntime" in linked, variant in EXTENSION_HOSTS)

    def test_notchwho_only_in_direct(self):
        # App Store builds never list or compile experimental extensions.
        for variant in VARIANTS:
            with self.subTest(variant=variant):
                targets = graph(variant)
                for name in ["Notchako", "NotchakoTests"]:
                    self.assertEqual("NOTCHWHO_EXTENSION" in defines(targets[name]), variant == DIRECT)
                    self.assertEqual("NotchWhoContract" in products(targets[name]), variant == DIRECT)
                if variant != DIRECT:
                    self.assertIn("ExtensionHost/NotchWho" if variant in EXTENSION_HOSTS else "ExtensionHost",
                                  targets["Notchako"]["exclude"])

    def test_kit_can_be_pinned_to_one_commit(self):
        revision = "0123456789abcdef0123456789abcdef01234567"
        description = package(DIRECT, NOTCHAKO_EXTENSIONKIT_URL=SDK_URL,
                              NOTCHAKO_EXTENSIONKIT_REVISION=revision)
        (dependency,) = description["dependencies"]
        (remote,) = dependency["sourceControl"]
        self.assertEqual(remote["requirement"], {"revision": [revision]})
        targets = {t["name"]: t for t in description["targets"]}
        packages = {d["product"][1] for d in targets["Notchako"]["dependencies"] if "product" in d}
        self.assertEqual(packages, {"Notchako-Extensions"})
        # Half a pin, arbitrary provider, and moving/short revision are refused.
        for variant in EXTENSION_HOSTS:
            self.assertNotEqual(dump(variant, NOTCHAKO_EXTENSIONKIT_URL=SDK_URL).returncode, 0)
            self.assertNotEqual(dump(variant, NOTCHAKO_EXTENSIONKIT_REVISION=revision).returncode, 0)
            self.assertNotEqual(dump(variant, NOTCHAKO_EXTENSIONKIT_URL="https://example.invalid/x.git",
                                     NOTCHAKO_EXTENSIONKIT_REVISION=revision).returncode, 0)
            for moving in ["main", "v1.0.0", "c4f0445", "g" * 40]:
                self.assertNotEqual(dump(variant, NOTCHAKO_EXTENSIONKIT_URL=SDK_URL,
                                         NOTCHAKO_EXTENSIONKIT_REVISION=moving).returncode, 0)

    def test_explicit_local_override_never_falls_back_silently(self):
        with tempfile.TemporaryDirectory() as temporary:
            local = Path(temporary) / "NotchakoExtensionKit"
            local.mkdir()
            for variant in EXTENSION_HOSTS:
                self.assertNotEqual(dump(variant, NOTCHAKO_EXTENSIONKIT_PATH=str(local)).returncode, 0)
            (local / "Package.swift").write_text("// explicit manifest fixture\n")
            for variant in EXTENSION_HOSTS:
                description = package(variant, NOTCHAKO_EXTENSIONKIT_PATH=str(local))
                (dependency,) = description["dependencies"]
                (filesystem,) = dependency["fileSystem"]
                self.assertEqual(Path(filesystem["path"]).resolve(), local.resolve())
                relative = os.path.relpath(local, ROOT)
                (relative_dependency,) = package(variant, NOTCHAKO_EXTENSIONKIT_PATH=relative)["dependencies"]
                (relative_filesystem,) = relative_dependency["fileSystem"]
                self.assertEqual(Path(relative_filesystem["path"]).resolve(), local.resolve())
                self.assertNotEqual(dump(variant, NOTCHAKO_EXTENSIONKIT_PATH=str(local),
                                         NOTCHAKO_EXTENSIONKIT_URL=SDK_URL,
                                         NOTCHAKO_EXTENSIONKIT_REVISION=SDK_REVISION).returncode, 0)


    def test_companions_switch_requires_the_app_store_edition(self):
        for edition in [("legacy", "1"), ("direct", "1")]:
            with self.subTest(edition=edition):
                self.assertNotEqual(dump(edition).returncode, 0)
        self.assertNotEqual(dump(("appstore", "yes")).returncode, 0)

    def test_target_membership_keeps_the_variants_apart(self):
        host_only = {"ExtensionHost", "UI/ExtensionActivities", "Settings/Extensions"}
        built_in = {"AudioLevelTap.swift", "NowPlayingAdapter.swift"}
        notchwho = {"ExtensionHost/NotchWho", "UI/ExtensionActivities/NotchWho"}
        expected = {
            LEGACY: host_only | {"Update"},
            APPSTORE: host_only | {"Update"},
            COMPANIONS: built_in | notchwho | {"Update"},
            DIRECT: built_in,
        }
        for variant, excluded in expected.items():
            with self.subTest(variant=variant):
                self.assertEqual(set(graph(variant)["Notchako"]["exclude"]), excluded)

    def test_updater_binary_is_absent_without_explicit_configuration(self):
        for variant in VARIANTS:
            with self.subTest(variant=variant):
                targets = graph(variant)
                self.assertNotIn("Sparkle", targets)
                self.assertNotIn("DIRECT_UPDATER", defines(targets["Notchako"]))

    def test_prepared_direct_updater_graph_does_not_leak_to_store(self):
        # Synthetic public-only values for manifest inspection; no dependency fetch
        # or private key is needed for swift package dump-package.
        import base64
        from sparkle_policy import configured_info, ALLOWED_FEEDS, SPARKLE_SHA256, SPARKLE_URL
        with tempfile.TemporaryDirectory() as tmp:
            prepared = Path(tmp) / "Direct-Info.plist"
            prepared.write_bytes(plistlib.dumps(configured_info(
                plist("Configuration/Direct-Info.plist"), sorted(ALLOWED_FEEDS)[0],
                base64.b64encode(bytes([1]) * 32).decode())))
            extra = {"NOTCHAKO_DIRECT_UPDATER_INFO_PLIST": str(prepared)}
            targets = graph(DIRECT, **extra)
            self.assertEqual(targets["Sparkle"]["url"], SPARKLE_URL)
            self.assertEqual(targets["Sparkle"]["checksum"], SPARKLE_SHA256)
            self.assertIn("DIRECT_UPDATER", defines(targets["Notchako"]))
            flags = linker_flags(targets["Notchako"])
            self.assertEqual(flags[flags.index("__info_plist") + 2], str(prepared))
            for variant in (LEGACY, APPSTORE, COMPANIONS):
                disabled = graph(variant, **extra)
                self.assertNotIn("Sparkle", disabled)
                self.assertNotIn("DIRECT_UPDATER", defines(disabled["Notchako"]))

    def test_each_variant_embeds_its_own_info_plist(self):
        expected = {
            LEGACY: "Support/Info.plist",
            APPSTORE: "Support/Info.plist",
            COMPANIONS: "Configuration/AppStore-Companions-Info.plist",
            DIRECT: "Configuration/Direct-Info.plist",
        }
        for variant, path in expected.items():
            with self.subTest(variant=variant):
                flags = linker_flags(graph(variant)["Notchako"])
                embedded = flags[flags.index("__info_plist") + 2]
                self.assertEqual(Path(embedded), ROOT / path)

    def test_companions_plist_only_drops_audio_capture(self):
        shipped = plist("Support/Info.plist")
        companions = plist("Configuration/AppStore-Companions-Info.plist")
        self.assertIn("NSAudioCaptureUsageDescription", shipped)
        self.assertNotIn("NSAudioCaptureUsageDescription", companions)
        version_keys = {"CFBundleVersion", "CFBundleShortVersionString"}
        self.assertEqual({k: v for k, v in companions.items() if k not in version_keys},
                         {k: v for k, v in shipped.items() if k not in version_keys | {"NSAudioCaptureUsageDescription"}})
        for info in (shipped, companions):
            self.assertTrue(all(isinstance(info.get(k), str) and info[k] for k in version_keys))

    def test_companions_entitlements_only_drop_audio_input(self):
        shipped = plist("Support/AppStore/Notchako.entitlements")
        companions = plist("Configuration/AppStore-Companions.entitlements")
        self.assertTrue(shipped["com.apple.security.device.audio-input"])
        self.assertNotIn("com.apple.security.device.audio-input", companions)
        self.assertEqual(companions, {k: v for k, v in shipped.items() if k != "com.apple.security.device.audio-input"})
        # The App Group needs the Team ID, so it is added when signing, not here.
        self.assertNotIn("com.apple.security.application-groups", companions)
        text = (ROOT / "Configuration/AppStore-Companions.entitlements").read_text()
        self.assertIn("application-groups", text)
        self.assertIn("<Team ID>.dev.fnsh.notchako", text)

    def test_bundle_identities_and_direct_runtime_entitlements_are_separate(self):
        store = plist("Support/Info.plist")
        direct = plist("Configuration/Direct-Info.plist")
        self.assertEqual(store["CFBundleIdentifier"], "dev.fnsh.notchako")
        self.assertEqual(plist("Configuration/AppStore-Companions-Info.plist")["CFBundleIdentifier"], "dev.fnsh.notchako")
        self.assertEqual(direct["CFBundleIdentifier"], "dev.fnsh.notchako.direct")
        ent = plist("Configuration/Direct.entitlements")
        self.assertTrue(ent["com.apple.security.device.camera"])
        self.assertFalse(ent.get("com.apple.security.get-task-allow", False))
        self.assertFalse(ent.get("com.apple.security.cs.disable-library-validation", False))

    def test_appstore_script_forces_store_graph_for_both_swift_invocations(self):
        source = (ROOT / "scripts/appstore.sh").read_text()
        for line in source.splitlines():
            if 'swift build "${FLAGS[@]}"' in line:
                self.assertIn("NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=0 swift build", line)


if __name__ == "__main__":
    unittest.main()
