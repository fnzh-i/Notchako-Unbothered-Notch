#!/usr/bin/env python3
import base64
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import sparkle_policy as p


class SparklePolicyTests(unittest.TestCase):
    def setUp(self):
        self.base = {"CFBundleIdentifier": p.DIRECT_BUNDLE}
        self.feed = sorted(p.ALLOWED_FEEDS)[0]
        self.key = base64.b64encode(b"\x01" * 32).decode()

    def test_only_direct_may_enable_updater(self):
        self.assertFalse(p.inspect_info(self.base, "direct"))
        config = p.configured_info(self.base, self.feed, self.key)
        self.assertTrue(p.inspect_info(config, "direct"))
        for edition in ("appstore", "appstore-companions", "legacy"):
            with self.assertRaises(ValueError):
                p.inspect_info(config, edition)
        with self.assertRaises(ValueError):
            p.configured_info({"CFBundleIdentifier":"dev.fnsh.notchako"}, self.feed, self.key)

    def test_missing_or_invalid_public_config_refused(self):
        for key in ("", "placeholder", base64.b64encode(bytes(32)).decode(), base64.b64encode(bytes(31)).decode()):
            with self.assertRaises(ValueError):
                p.configured_info(self.base, self.feed, key)
        for feed in ("", "http://github.com/x", "https://example.com/appcast.xml", self.feed + "?x=1"):
            with self.assertRaises(ValueError):
                p.configured_info(self.base, feed, self.key)

    def test_no_unverified_or_silent_update_metadata(self):
        config = p.configured_info(self.base, self.feed, self.key)
        for key in p.SETTINGS:
            with self.subTest(key=key):
                invalid = config.copy()
                invalid[key] = 1 if type(config[key]) is bool else True
                with self.assertRaises(ValueError):
                    p.inspect_info(invalid, "direct")
                invalid = config.copy()
                invalid.pop(key)
                with self.assertRaises(ValueError):
                    p.inspect_info(invalid, "direct")
        with self.assertRaises(ValueError):
            p.inspect_info(dict(config, SUWhatever=True), "direct")

    def test_inventory_rejects_escaped_symlink_changed_resource_and_extra_code(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            framework = root / "Sparkle.framework"
            framework.mkdir()
            data = framework / "resource"
            data.write_text("reviewed")
            link = framework / "alias"
            link.symlink_to("resource")
            expected = root / "inventory.json"
            import json
            expected.write_text(json.dumps(p.inventory(framework)))
            with patch.object(p, "INVENTORY", expected):
                p.verify_tree(framework)
                data.write_text("tampered")
                with self.assertRaises(ValueError):
                    p.verify_tree(framework)
                data.write_text("reviewed")
                extra = framework / "unknown"
                extra.write_bytes(b"x")
                with self.assertRaises(ValueError):
                    p.verify_tree(framework)
                extra.unlink()
                link.unlink()
                link.symlink_to("../inventory.json")
                with self.assertRaises(ValueError):
                    p.verify_tree(framework)


if __name__ == "__main__":
    unittest.main()
