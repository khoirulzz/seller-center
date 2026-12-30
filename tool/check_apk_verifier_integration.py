"""No-secret smoke test against the runner's real Android SDK apksig library.

All temporary fixture material is discarded, never included in an artifact.
"""
import hashlib
from pathlib import Path
import sys
import tempfile

from sign_release_apks import (
    SigningError, compile_apk_verifier, find_build_tools, run_checked,
    verify_apk_with_java, verify_signer_identity,
)


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Expected path to one unsigned fixture APK")
    unsigned = Path(sys.argv[1]).resolve()
    tools = find_build_tools()
    with tempfile.TemporaryDirectory(prefix="apk-verifier-ci-fixture-") as temp:
        directory = Path(temp)
        classpath = compile_apk_verifier(tools, directory)
        try:
            verify_apk_with_java(classpath, unsigned)
        except SigningError:
            print("Independent apksig rejected the unsigned fixture.")
        else:
            raise SystemExit("Independent verifier incorrectly accepted unsigned APK")

        # A disposable CI-only certificate, NOT the permanent release keystore.
        key = directory / "fixture-key.p12"
        signed = directory / "fixture-signed.apk"
        password = "ci-public-test-only"
        run_checked([
            "keytool", "-genkeypair", "-alias", "fixture", "-keystore", str(key),
            "-storetype", "PKCS12", "-storepass", password, "-keypass", password,
            "-dname", "CN=Disposable CI fixture", "-keyalg", "RSA", "-keysize",
            "2048", "-validity", "1", "-noprompt",
        ], "Generate disposable CI fixture")
        der = run_checked([
            "keytool", "-exportcert", "-keystore", str(key), "-alias", "fixture",
            "-storepass", password,
        ], "Export disposable certificate", text=False).stdout
        expected = hashlib.sha256(der).hexdigest()
        run_checked([
            str(tools / "apksigner"), "sign", "--ks", str(key), "--ks-key-alias", "fixture",
            "--ks-pass", "pass:" + password, "--key-pass", "pass:" + password,
            "--out", str(signed), str(unsigned),
        ], "Sign disposable fixture copy")
        cli = run_checked([
            str(tools / "apksigner"), "verify", "--verbose", "--print-certs", str(signed),
        ], "Verify disposable fixture cryptographic signature")
        digest = verify_apk_with_java(classpath, signed)
        verify_signer_identity(digest, cli.stdout, cli.stderr, expected)
        print("Independent apksig verified the disposable fixture certificate against DER SHA-256.")


if __name__ == "__main__":
    main()
