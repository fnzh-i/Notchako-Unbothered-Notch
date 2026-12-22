import base64
import tempfile
import unittest
from pathlib import Path
import validate_direct_appcast as policy

class AppcastTests(unittest.TestCase):
    def test_only_exact_stable_full_archive(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            archive = root / "Notchako-Direct-1.2.0.zip"
            archive.write_bytes(b"not an actual update")  # synthetic shape-test only
            xml = root / "appcast.xml"
            signature = base64.b64encode(b"\x01" * 64).decode()
            sample = (
                '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><sparkle:bundleIdentifier>dev.fnsh.notchako.direct</sparkle:bundleIdentifier><item>'
                '<sparkle:version>8</sparkle:version><sparkle:shortVersionString>1.2.0</sparkle:shortVersionString>'
                '<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>'
                '<enclosure url="https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v1.2.0/Notchako-Direct-1.2.0.zip" '
                f'length="{archive.stat().st_size}" sparkle:edSignature="{signature}"/>'
                '</item></channel></rss>'
            )
            xml.write_text(sample)
            self.assertEqual(policy.validate(xml, archive, "1.2.0", "8"), signature)
            for invalid in [
                sample.replace("dev.fnsh.notchako.direct", "dev.fnsh.notchako"),
                sample.replace("</rss>", "<channel/></rss>"),
                sample.replace(signature, "invalid"),
                sample.replace('v1.2.0/', 'latest/'),
                sample.replace(f'sparkle:edSignature="{signature}"', 'sparkle:installationType="package"'),
                sample.replace('>8</sparkle:version>', '>7</sparkle:version>'),
                sample.replace('>15.0</sparkle:minimumSystemVersion>', '>12.0</sparkle:minimumSystemVersion>'),
                sample.replace('</item>', '<sparkle:channel>beta</sparkle:channel></item>'),
                sample.replace('</item>', '<sparkle:deltas/></item>'),
                sample.replace(f'length="{archive.stat().st_size}"', 'length="1"'),
            ]:
                xml.write_text(invalid)
                with self.assertRaises(ValueError):
                    policy.validate(xml, archive, "1.2.0", "8")
