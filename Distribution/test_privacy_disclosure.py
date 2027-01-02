"""Read-only source and metadata gates, no build, signing or permission prompts."""
from pathlib import Path
import plistlib
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PrivacyDisclosureTests(unittest.TestCase):
    def test_about_has_explicit_accessible_https_link(self):
        source = (ROOT / "Sources/Notchako/AppInfo.swift").read_text()
        settings = (ROOT / "Sources/Notchako/SettingsView.swift").read_text()
        self.assertIn('static let privacyPolicy = URL(string: "https://notchako-website.vercel.app/privacy")!', source)
        self.assertIn('Link("Privacy Policy", destination: AppInfo.privacyPolicy)', settings)
        self.assertIn('accessibilityHint("Opens the privacy policy in your browser")', settings)
        self.assertNotIn('no data is ever collected or sent anywhere', settings)
        self.assertIn('separately installed Browser Live Audio companion', settings)

    def test_purpose_strings_describe_network_and_permissions_without_new_entitlements(self):
        files = ["Support/Info.plist", "Configuration/Direct-Info.plist", "Configuration/AppStore-Companions-Info.plist"]
        for file in files:
            with self.subTest(file=file):
                info = plistlib.loads((ROOT / file).read_bytes())
                self.assertIn("Spotify cover art may be requested over HTTPS", info["NSAppleEventsUsageDescription"])
                for key in ("NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription"):
                    self.assertIn("upcoming calendar events locally", info[key])
                self.assertIn("live mirror", info["NSCameraUsageDescription"])
                self.assertNotIn("NotchWho", info["NSCameraUsageDescription"])
                if file == "Support/Info.plist":
                    self.assertIn("system audio in memory", info["NSAudioCaptureUsageDescription"])
                else:
                    self.assertNotIn("NSAudioCaptureUsageDescription", info)

    def test_unpublished_policy_draft_has_data_flows_and_deployment_gate(self):
        policy = (ROOT / "docs/privacy-disclosure-draft.md").read_text()
        for text in ("requested artwork address", "automatic checks", "Remove shelf items", "Privacy & Security", "currently unsubmitted", "ships no recognition models", "Vercel", "actual publication date"):
            self.assertIn(text, policy)
        self.assertNotIn("no data is ever collected or sent anywhere", policy)


if __name__ == "__main__":
    unittest.main()
