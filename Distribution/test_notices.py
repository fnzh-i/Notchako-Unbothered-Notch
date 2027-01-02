"""No build, signing, network or installation; exercise package notice staging."""
import hashlib
import pathlib
import tempfile
import unittest
from unittest.mock import patch

from Distribution import notices


class NoticeInventoryTests(unittest.TestCase):
    def test_all_editions_have_exact_distinct_inventory_and_bytes(self):
        policies = {
            ("legacy", False): {"Notchako-MIT.txt", "MediaRemoteAdapter-BSD-3-Clause.txt"},
            ("appstore", False): {"Notchako-MIT.txt"},
            ("appstore-companions", False): {"Notchako-MIT.txt", "NotchakoExtensionKit-MIT.txt"},
            ("direct", False): {"Notchako-MIT.txt", "NotchakoExtensionKit-MIT.txt"},
            ("direct", True): {"Notchako-MIT.txt", "NotchakoExtensionKit-MIT.txt", "Sparkle-2.11.0.txt"},
        }
        for (edition, updater), names in policies.items():
            with self.subTest(edition=edition, updater=updater), tempfile.TemporaryDirectory() as folder:
                resources = pathlib.Path(folder)
                notices.apply("copy", edition, updater, resources)
                notices.apply("verify", edition, updater, resources)
                self.assertEqual({p.name for p in (resources / "Notices").iterdir()}, names)
                for name in names:
                    relative, pinned = notices.SOURCES[name]
                    value = (resources / "Notices" / name).read_bytes()
                    self.assertEqual(value, (notices.ROOT / relative).read_bytes())
                    if pinned:
                        self.assertEqual(hashlib.sha256(value).hexdigest(), pinned)

    def test_no_updater_notice_outside_direct(self):
        for edition in ("legacy", "appstore", "appstore-companions"):
            with self.subTest(edition=edition), self.assertRaises(ValueError):
                notices.expected(edition, True)

    def test_verify_fails_when_missing_altered_or_unexpected(self):
        with tempfile.TemporaryDirectory() as folder:
            resources = pathlib.Path(folder)
            with self.assertRaises(ValueError):
                notices.apply("verify", "direct", True, resources)
            notices.apply("copy", "direct", True, resources)
            path = resources / "Notices" / "Sparkle-2.11.0.txt"
            original = path.read_bytes()
            path.unlink()
            with self.assertRaises(ValueError):
                notices.apply("verify", "direct", True, resources)
            path.write_bytes(original + b"altered")
            with self.assertRaises(ValueError):
                notices.apply("verify", "direct", True, resources)
            path.write_bytes(original)
            with self.assertRaises(ValueError):
                notices.apply("verify", "appstore", False, resources)
            with self.assertRaises(ValueError):
                notices.apply("verify", "direct", False, resources)
            with self.assertRaises(FileExistsError):
                notices.apply("copy", "direct", True, resources)

    def test_no_linked_notice_files_or_directories(self):
        with tempfile.TemporaryDirectory() as folder:
            resources = pathlib.Path(folder)
            notices.apply("copy", "appstore", False, resources)
            path = resources / "Notices" / "Notchako-MIT.txt"
            source = resources / "outside.txt"
            source.write_bytes(path.read_bytes())
            path.unlink()
            path.symlink_to(source)
            with self.assertRaises(ValueError):
                notices.apply("verify", "appstore", False, resources)
            path.unlink()
            path.parent.rmdir()
            elsewhere = resources / "elsewhere"
            elsewhere.mkdir()
            (resources / "Notices").symlink_to(elsewhere, target_is_directory=True)
            with self.assertRaises(ValueError):
                notices.apply("verify", "appstore", False, resources)

    def test_pinned_source_hash_mismatch_refuses_packaging(self):
        path, _ = notices.SOURCES["Sparkle-2.11.0.txt"]
        with patch.dict(notices.SOURCES, {"Sparkle-2.11.0.txt": (path, "0" * 64)}):
            with self.assertRaisesRegex(ValueError, "provenance mismatch"):
                notices.expected("direct", True)

    def test_actual_sdk_source_license_matches_reviewed_notice(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            source = root / "Notchako-Extensions"
            nested = source / "Packages" / "NotchakoExtensionKit"
            nested.mkdir(parents=True)
            license_path = source / "LICENSE"
            content = notices.expected("direct", False)["NotchakoExtensionKit-MIT.txt"]
            license_path.write_bytes(content)
            for sdk_source in (source, nested):
                notices.verify_sdk_source(sdk_source)
                resources = root / ("resources-" + sdk_source.name)
                resources.mkdir()
                notices.apply("copy", "direct", False, resources, sdk_source)
                notices.apply("verify", "direct", False, resources)
            license_path.write_bytes(b"unreviewed terms")
            with self.assertRaisesRegex(ValueError, "license differs"):
                notices.verify_sdk_source(nested)
            license_path.unlink()
            with self.assertRaisesRegex(ValueError, "no regular LICENSE"):
                notices.verify_sdk_source(source)
            (nested / "LICENSE").write_bytes(content)
            notices.verify_sdk_source(nested)

    def test_packagers_and_verifier_call_notice_gate(self):
        scripts = notices.ROOT / "scripts"
        for filename, edition in [("bundle.sh", "legacy"), ("appstore.sh", "appstore"),
                                  ("appstore-companions.sh", "appstore-companions"), ("direct.sh", "direct")]:
            with self.subTest(edition=edition):
                source = (scripts / filename).read_text()
                self.assertEqual(source.count(f"Distribution/notices.py copy {edition} "), 1)
                if edition in ("direct", "appstore-companions"):
                    self.assertIn('--sdk-source "${KIT:-$SCRATCH/checkouts/Notchako-Extensions}"', source)
                self.assertLess(source.index("Distribution/notices.py copy"), source.rindex("codesign"))
        verifier = (scripts / "verify-distribution.sh").read_text()
        self.assertIn('Distribution/notices.py verify "$EDITION" "$UPDATER"', verifier)
        self.assertLess(verifier.index("Distribution/notices.py verify"), verifier.index("codesign --verify"))


if __name__ == "__main__":
    unittest.main()
