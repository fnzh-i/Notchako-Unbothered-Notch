"""Build-graph regression checks; no camera, signing credentials, or upload needed."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


def graph(edition):
    env = dict(os.environ, NOTCHAKO_EDITION=edition)
    result = subprocess.run(
        ["swift", "package", "--disable-sandbox", "dump-package"],
        cwd=ROOT, env=env, capture_output=True, text=True, check=True,
    )
    return {target["name"]: target for target in json.loads(result.stdout)["targets"]}


class DistributionConfigurationTests(unittest.TestCase):
    def test_appstore_graph_excludes_biometric_module_and_tests(self):
        targets = graph("appstore")
        self.assertNotIn("NotchWho", targets)
        self.assertNotIn("NotchWhoTests", targets)
        deps = str(targets["Notchako"]["dependencies"])
        self.assertNotIn("NotchWho", deps)
        settings = str(targets["Notchako"]["settings"])
        self.assertIn("APPSTORE", settings)
        self.assertIn("APP_STORE", settings)
        self.assertNotIn("DIRECT_DISTRIBUTION", settings)

    def test_direct_graph_explicitly_contains_module_and_tests(self):
        targets = graph("direct")
        self.assertIn("NotchWho", targets)
        self.assertIn("NotchWhoTests", targets)
        self.assertIn("NotchWho", str(targets["Notchako"]["dependencies"]))
        settings = str(targets["Notchako"]["settings"])
        self.assertIn("DIRECT_DISTRIBUTION", settings)
        self.assertNotIn("APPSTORE", settings)
        self.assertNotIn("APP_STORE", settings)

    def test_legacy_graph_remains_without_biometrics(self):
        targets = graph("legacy")
        self.assertNotIn("NotchWho", targets)
        self.assertNotIn("DIRECT_DISTRIBUTION", str(targets["Notchako"]["settings"]))

    def test_bundle_identities_and_direct_runtime_entitlements_are_separate(self):
        store = plistlib.loads((ROOT / "Support/Info.plist").read_bytes())
        direct = plistlib.loads((ROOT / "Configuration/Direct-Info.plist").read_bytes())
        self.assertEqual(store["CFBundleIdentifier"], "dev.fnsh.notchako")
        self.assertEqual(direct["CFBundleIdentifier"], "dev.fnsh.notchako.direct")
        ent = plistlib.loads((ROOT / "Configuration/Direct.entitlements").read_bytes())
        self.assertTrue(ent["com.apple.security.device.camera"])
        self.assertFalse(ent.get("com.apple.security.get-task-allow", False))
        self.assertFalse(ent.get("com.apple.security.cs.disable-library-validation", False))

    def test_appstore_script_forces_store_graph_for_both_swift_invocations(self):
        source = (ROOT / "scripts/appstore.sh").read_text()
        for line in source.splitlines():
            if 'swift build "${FLAGS[@]}"' in line:
                self.assertIn("NOTCHAKO_EDITION=appstore swift build", line)


if __name__ == "__main__":
    unittest.main()
