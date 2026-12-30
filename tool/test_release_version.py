import unittest
from pathlib import Path

from release_version import PACKAGE_ID, parse_version, verify_badging


class ReleaseVersionTest(unittest.TestCase):
    def parse(self, carrier, public):
        return parse_version(f"version: {carrier}\n", f"static const String appVersion = '{public}';")

    def test_repo_version(self):
        root = Path(__file__).resolve().parents[1]
        name, code = parse_version((root / "pubspec.yaml").read_text(), (root / "lib/core/config/app_config.dart").read_text())
        self.assertEqual(name.count("."), 3)
        self.assertGreaterEqual(code, 9)

    def test_release_progression(self):
        for carrier, public, code in [
            ("26.0.1+9", "26.0.1.1", 9),
            ("26.0.1+10", "26.0.1.2", 10),
            ("26.0.2+11", "26.0.2.2", 11),
            ("26.1.2+12", "26.1.2.2", 12),
        ]:
            with self.subTest(public=public):
                self.assertEqual(self.parse(carrier, public), (public, code))

    def test_reject_invalid_carrier_or_mismatch(self):
        for carrier, public in [
            ("26.0.1.1+9", "26.0.1.1"),
            ("26.0.2+9", "26.0.1.1"),
            ("26.0.1+8", "26.0.1.1"),
            ("26.0.1+9", "26.0.1"),
            ("26.0.1+9", "26.0.1.01"),
        ]:
            with self.subTest(carrier=carrier, public=public), self.assertRaises(ValueError):
                self.parse(carrier, public)

    def test_apk_badging(self):
        metadata = verify_badging(f"package: name='{PACKAGE_ID}' versionCode='9' versionName='26.0.1.1'\n", "26.0.1.1", 9)
        self.assertEqual(metadata["version_name"], "26.0.1.1")
        for name, version, code in [(PACKAGE_ID, "26.0.1", 9), (PACKAGE_ID, "26.0.1.1", 2009), ("other.package", "26.0.1.1", 9)]:
            with self.subTest(name=name, version=version, code=code), self.assertRaises(ValueError):
                verify_badging(f"package: name='{name}' versionCode='{code}' versionName='{version}'", "26.0.1.1", 9)


if __name__ == "__main__":
    unittest.main()
