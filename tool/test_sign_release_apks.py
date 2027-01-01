import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from release_version import PACKAGE_ID
from sign_release_apks import (
    APK_NAMES,
    UNIVERSAL_NAME,
    UNIVERSAL_ABIS,
    FULL_RELEASE_NAMES,
    verify_release_abis,
    EXPECTED_CERT_SHA256,
    SigningError,
    parse_signer_sha256,
    parse_java_verifier_digest,
    verify_signer_identity,
    verify_fingerprint,
    verify_source_manifest,
)

OTHER = "f" * 64


class SignerCertificateTest(unittest.TestCase):
    def test_legacy_numbered_signer(self):
        output = f"Verifies\nSigner #1 certificate SHA-256 digest: {EXPECTED_CERT_SHA256}\n"
        self.assertEqual(parse_signer_sha256(output), EXPECTED_CERT_SHA256)

    def test_modern_sdk_range_and_stderr(self):
        output = (
            f"Signer (minSdkVersion=24, maxSdkVersion=32) certificate SHA-256 digest: {EXPECTED_CERT_SHA256}\n"
            f"Signer (minSdkVersion=33, maxSdkVersion=2147483647) certificate SHA-256 digest: {EXPECTED_CERT_SHA256}\n"
        )
        self.assertEqual(parse_signer_sha256("Verifies\n", output), EXPECTED_CERT_SHA256)

    def test_uppercase_colon_format_and_duplicate(self):
        colon = ":".join(EXPECTED_CERT_SHA256[i:i+2].upper() for i in range(0, 64, 2))
        output = f"Signer #1 certificate SHA256 fingerprint: {colon}\n"
        self.assertEqual(parse_signer_sha256(output, output), EXPECTED_CERT_SHA256)

    def test_no_substitute_for_signer_certificate(self):
        for output in [
            f"Signer #1 public key SHA-256 digest: {EXPECTED_CERT_SHA256}",
            f"Source Stamp Signer certificate SHA-256 digest: {EXPECTED_CERT_SHA256}",
            "Verifies",
            "Signer #1 certificate SHA-256 digest: malformed",
        ]:
            with self.subTest(output=output), self.assertRaises(SigningError):
                parse_signer_sha256(output)

    def test_source_stamp_ignored_but_distinct_signers_rejected(self):
        signer = f"Signer #1 certificate SHA-256 digest: {EXPECTED_CERT_SHA256}\n"
        self.assertEqual(parse_signer_sha256(signer + f"Source Stamp Signer certificate SHA-256 digest: {OTHER}"), EXPECTED_CERT_SHA256)
        with self.assertRaises(SigningError):
            parse_signer_sha256(signer, f"Signer #2 certificate SHA-256 digest: {OTHER}")

    def test_expected_fingerprint_is_pinned(self):
        self.assertEqual(verify_fingerprint(EXPECTED_CERT_SHA256), EXPECTED_CERT_SHA256)
        with self.assertRaises(SigningError):
            verify_fingerprint(OTHER)


    def test_java_fingerprint_required_even_if_cli_text_absent(self):
        self.assertEqual(verify_signer_identity(EXPECTED_CERT_SHA256, "Verifies", "", EXPECTED_CERT_SHA256), EXPECTED_CERT_SHA256)
        with self.assertRaises(SigningError):
            verify_signer_identity(OTHER, "Verifies", "", EXPECTED_CERT_SHA256)

    def test_cli_certificate_must_match_independent_result_when_present(self):
        correct = f"Signer #1 certificate SHA-256 digest: {EXPECTED_CERT_SHA256}"
        self.assertEqual(verify_signer_identity(EXPECTED_CERT_SHA256, correct, "", EXPECTED_CERT_SHA256), EXPECTED_CERT_SHA256)
        for output in (f"Signer #1 certificate SHA-256 digest: {OTHER}", "Signer #1 certificate SHA-256 digest: malformed"):
            with self.subTest(output=output), self.assertRaises(SigningError):
                verify_signer_identity(EXPECTED_CERT_SHA256, output, "", EXPECTED_CERT_SHA256)

    def test_java_output_is_single_strict_fingerprint(self):
        output = f"APK_SIGNER_SHA256={EXPECTED_CERT_SHA256}\n"
        self.assertEqual(parse_java_verifier_digest(output), EXPECTED_CERT_SHA256)
        for malformed in ("", "APK_SIGNER_SHA256=abc", output + output):
            with self.subTest(malformed=malformed), self.assertRaises(SigningError):
                parse_java_verifier_digest(malformed)


class ReleaseMetadataTest(unittest.TestCase):
    def setUp(self):
        self.observed = {name: {"package": PACKAGE_ID, "version_name": "26.0.1.1", "version_code": 9}
                         for name in APK_NAMES}
        self.manifest = {
            "version_name": "26.0.1.1", "version_code": 9,
            "apks": [dict(file=name, **entry) for name, entry in self.observed.items()],
        }

    def test_all_abis_match(self):
        self.assertEqual(verify_source_manifest(self.observed, self.manifest), ("26.0.1.1", 9))

    def test_reject_missing_or_wrong_abi(self):
        observed = dict(self.observed)
        observed.pop(next(iter(observed)))
        with self.assertRaises(SigningError):
            verify_source_manifest(observed, self.manifest)

    def test_reject_different_versions(self):
        observed = dict(self.observed)
        first = next(iter(observed))
        observed[first] = dict(observed[first], version_code=2009)
        with self.assertRaises(SigningError):
            verify_source_manifest(observed, self.manifest)

    def test_reject_manifest_mismatch_and_duplicate(self):
        for manifest in (
            dict(self.manifest, version_code=8),
            dict(self.manifest, apks=[self.manifest["apks"][0]] * 3),
        ):
            with self.subTest(manifest=manifest), self.assertRaises(SigningError):
                verify_source_manifest(self.observed, manifest)

    def test_universal_release_requires_all_native_libraries(self):
        entry = {"package": PACKAGE_ID, "version_name": "26.0.2.2", "version_code": 11}
        observed = {name: entry for name in FULL_RELEASE_NAMES}
        manifest = {"version_name": "26.0.2.2", "version_code": 11, "apks": [dict(file=name, **entry) for name in observed]}
        self.assertEqual(verify_source_manifest(observed, manifest), ("26.0.2.2", 11))
        for incomplete_set in (APK_NAMES, {UNIVERSAL_NAME}, FULL_RELEASE_NAMES - {"app-arm64-v8a-release.apk"}):
            with self.subTest(incomplete_set=incomplete_set), self.assertRaises(SigningError):
                verify_source_manifest({name: entry for name in incomplete_set}, None)
        with TemporaryDirectory() as directory:
            path = Path(directory) / UNIVERSAL_NAME
            with ZipFile(path, "w") as archive:
                for abi in UNIVERSAL_ABIS:
                    for lib in ("libflutter.so", "libapp.so"):
                        archive.writestr(f"lib/{abi}/{lib}", b"fixture")
            verify_release_abis(path)
            with ZipFile(path, "w") as archive:
                archive.writestr("lib/arm64-v8a/libflutter.so", b"fixture")
            with self.assertRaises(SigningError):
                verify_release_abis(path)

    def test_split_release_has_exactly_the_named_native_abi(self):
        with TemporaryDirectory() as directory:
            for abi in UNIVERSAL_ABIS:
                path = Path(directory) / f"app-{abi}-release.apk"
                with ZipFile(path, "w") as archive:
                    for lib in ("libflutter.so", "libapp.so"):
                        archive.writestr(f"lib/{abi}/{lib}", b"fixture")
                verify_release_abis(path)
                with ZipFile(path, "a") as archive:
                    other = next(iter(UNIVERSAL_ABIS - {abi}))
                    archive.writestr(f"lib/{other}/libflutter.so", b"fixture")
                with self.assertRaises(SigningError):
                    verify_release_abis(path)


if __name__ == "__main__":
    unittest.main()
