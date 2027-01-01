"""Sign verified unsigned release APKs with the permanent Android release key."""
import base64
import hashlib
import json
import os
from pathlib import Path
from zipfile import ZipFile
import re
import subprocess
import tempfile

from release_version import PACKAGE_ID

# Public X.509 SHA-256 fingerprint, not a credential. Changing the signing
# identity requires an explicit reviewed change to this pin.
EXPECTED_CERT_SHA256 = "de3fb0c46a067b23c2583e6b5d433ea627a0c05214398ffe181d0a0e0899c38d"
APK_NAMES = {
    "app-arm64-v8a-release.apk",
    "app-armeabi-v7a-release.apk",
    "app-x86_64-release.apk",
}
UNIVERSAL_NAME = "app-universal-release.apk"
UNIVERSAL_ABIS = {"arm64-v8a", "armeabi-v7a", "x86_64"}
FULL_RELEASE_NAMES = APK_NAMES | {UNIVERSAL_NAME}

# New apksigner versions describe signers by their SDK range rather than #1.
# Only APK signer certificates qualify, never a source stamp or public key hash.
SIGNER_PREFIX = r"^\s*Signer(?:\s+#\d+)?(?:\s+\([^\r\n)]+\))*\s+certificate\s+SHA[- ]?256\s+(?:digest|fingerprint)\s*:"
SIGNER_DIGEST = re.compile(
    SIGNER_PREFIX + r"\s*([0-9a-f]{64}|(?:[0-9a-f]{2}:){31}[0-9a-f]{2})\s*$",
    re.IGNORECASE,
)
SIGNER_CANDIDATE = re.compile(SIGNER_PREFIX, re.IGNORECASE)


class SigningError(Exception):
    """A safe diagnostic that never prints keystore inputs or command arguments."""


class MissingSignerDigest(SigningError):
    """CLI verified the APK but did not report a recognized digest label."""


def parse_signer_sha256(stdout, stderr=""):
    """Identify the single expected certificate, including range-specific signers."""
    digests = set()
    for line in (stdout + "\n" + stderr).splitlines():
        line = re.sub(r"\x1b\[[0-9;]*m", "", line)
        if not SIGNER_CANDIDATE.match(line):
            continue
        match = SIGNER_DIGEST.fullmatch(line)
        if not match:
            raise SigningError("Malformed APK signer certificate SHA-256 digest.")
        digests.add(match.group(1).replace(":", "").lower())
    if not digests:
        raise MissingSignerDigest("APK signature verified, but no APK signer certificate SHA-256 digest was reported.")
    if len(digests) != 1:
        raise SigningError("APK contains distinct signer certificates; expected one permanent identity.")
    return next(iter(digests))


def verify_fingerprint(actual, expected=EXPECTED_CERT_SHA256):
    if not re.fullmatch(r"[0-9a-f]{64}", actual) or actual != expected:
        raise SigningError("Signing certificate does not match the reviewed permanent SHA-256 fingerprint.")
    return actual


def run_checked(args, label, *, text=True):
    """Capture subprocess output; never echo credentials or exception argv."""
    try:
        result = subprocess.run(args, capture_output=True, text=text, check=False)
    except OSError:
        raise SigningError(f"{label} could not be started.") from None
    if result.returncode:
        raise SigningError(f"{label} failed (exit {result.returncode}).") from None
    return result


def find_build_tools():
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        raise SigningError("Android SDK path is unavailable.")
    candidates = list(Path(sdk).glob("build-tools/*/apksigner"))
    if not candidates:
        raise SigningError("apksigner is unavailable.")
    return max(candidates, key=lambda p: tuple(int(n) for n in re.findall(r"\d+", p.parent.name))).parent


def compile_apk_verifier(tools, directory):
    """Compile against the selected SDK's official bundled apksig library."""
    jar = tools / "lib" / "apksigner.jar"
    if not jar.is_file():
        raise SigningError("Selected Android SDK is missing lib/apksigner.jar.")
    source = Path(__file__).with_name("VerifyApkCertificate.java")
    run_checked(["javac", "-cp", str(jar), "-d", str(directory), str(source)],
                "Compile independent apksig verifier")
    return os.pathsep.join([str(directory), str(jar)])


def parse_java_verifier_digest(output):
    matches = re.findall(r"^APK_SIGNER_SHA256=([0-9a-f]{64})\s*$", output, re.M)
    if len(matches) != 1:
        raise SigningError("Independent apksig verifier did not return exactly one signer fingerprint.")
    return matches[0]


def verify_apk_with_java(classpath, apk):
    result = run_checked(
        ["java", "-cp", classpath, "VerifyApkCertificate", str(apk)],
        "Independent apksig signature and certificate verification",
    )
    return parse_java_verifier_digest(result.stdout)


def verify_signer_identity(java_digest, cli_stdout, cli_stderr, expected):
    """Java API is authoritative; CLI text is a strict additional check when present."""
    digest = verify_fingerprint(java_digest, expected)
    try:
        cli_digest = parse_signer_sha256(cli_stdout, cli_stderr)
    except MissingSignerDigest:
        print("CLI certificate label unavailable; independent apksig certificate verification passed.")
    else:
        verify_fingerprint(cli_digest, digest)
    return digest


def apk_badging(tools, apk):
    result = run_checked([str(tools / "aapt"), "dump", "badging", str(apk)], "Read APK package metadata")
    match = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", result.stdout, re.M)
    if not match:
        raise SigningError("APK package/version metadata could not be read.")
    package, code, name = match.groups()
    if package != PACKAGE_ID or not re.fullmatch(r"\d+(?:\.\d+){2,3}", name) or int(code) < 1:
        raise SigningError("APK package or version metadata is invalid.")
    return {"package": package, "version_name": name, "version_code": int(code)}


def verify_source_manifest(observed, manifest):
    """Enforce matching package/version and the expected release layout."""
    if set(observed) not in (APK_NAMES, FULL_RELEASE_NAMES):
        raise SigningError("Expected all three architecture APKs and, for current releases, the universal APK.")
    versions = {
        (entry["package"], entry["version_name"], entry["version_code"])
        for entry in observed.values()
    }
    if len(versions) != 1:
        raise SigningError("Architecture APK package or versions do not match.")
    package, name, code = next(iter(versions))
    if package != PACKAGE_ID:
        raise SigningError("Unexpected Android application ID.")
    if code >= 11 and set(observed) != FULL_RELEASE_NAMES:
        raise SigningError("Version code 11 onward requires the universal APK and all three architecture APKs.")
    # The historical unsigned build predates this manifest; new builds carry it.
    if manifest is not None:
        expected = manifest.get("apks")
        if not isinstance(expected, list) or len(expected) != len(observed):
            raise SigningError("Source RELEASE_VERSION.json has invalid APK entries.")
        by_file = {}
        for entry in expected:
            if not isinstance(entry, dict) or not isinstance(entry.get("file"), str):
                raise SigningError("Source RELEASE_VERSION.json has an invalid APK entry.")
            by_file[entry["file"]] = {key: entry.get(key) for key in ("package", "version_name", "version_code")}
        if by_file != observed or manifest.get("version_name") != name or manifest.get("version_code") != code:
            raise SigningError("Source RELEASE_VERSION.json does not match the actual APK metadata.")
    return name, code


def verify_release_abis(path):
    if path.name == UNIVERSAL_NAME:
        expected = UNIVERSAL_ABIS
    elif path.name in APK_NAMES:
        expected = {path.name.removeprefix("app-").removesuffix("-release.apk")}
    else:
        raise SigningError("Unexpected release APK filename.")
    with ZipFile(path) as archive:
        names = set(archive.namelist())
        present = {name.split("/")[1] for name in names
                   if name.startswith("lib/") and name.endswith(".so") and len(name.split("/")) == 3}
        if present != expected:
            raise SigningError(f"Native architecture set does not match {path.name}.")
        for abi in expected:
            for lib in ("libflutter.so", "libapp.so"):
                if f"lib/{abi}/{lib}" not in names:
                    raise SigningError(f"Release APK missing {abi}/{lib}.")
    print("Release APK verified:", path.name, ", ".join(sorted(expected)))


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main():
    tools = find_build_tools()
    print(f"Android SDK build-tools: {tools.name}")

    unsigned = Path("unsigned")
    source_apks = sorted(unsigned.glob("*.apk"))
    if {apk.name for apk in source_apks} not in (APK_NAMES, FULL_RELEASE_NAMES):
        raise SigningError("Unexpected unsigned release APK set.")
    for apk in source_apks:
        verify_release_abis(apk)
    observed = {apk.name: apk_badging(tools, apk) for apk in source_apks}
    manifest_path = unsigned / "RELEASE_VERSION.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else None
    version, build = verify_source_manifest(observed, manifest)
    metadata = json.loads((Path(os.environ["RUNNER_TEMP"]) / "source-release.json").read_text())
    # Legacy source builds before the new versioning scheme had no manifest;
    # every current release (code 9 onward) must include it.
    if manifest is None and build >= 9:
        raise SigningError("Current unsigned APK release is missing RELEASE_VERSION.json.")
    metadata["apks"] = []

    key = Path(os.environ["RUNNER_TEMP"]) / "nalaro-release.jks"
    created = False
    verifier_dir = tempfile.TemporaryDirectory(prefix="apk-verifier-", dir=os.environ["RUNNER_TEMP"])
    try:
        classpath = compile_apk_verifier(tools, Path(verifier_dir.name))
        descriptor = os.open(key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        created = True
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(base64.b64decode(os.environ["ANDROID_KEYSTORE_BASE64"], validate=True))

        # keytool emits the selected alias's public certificate in binary DER.
        # Hash its bytes without writing or printing keystore/certificate contents.
        certificate = run_checked(
            ["keytool", "-exportcert", "-keystore", str(key), "-alias",
             os.environ["ANDROID_KEY_ALIAS"], "-storepass:env", "ANDROID_KEYSTORE_PASSWORD"],
            "Export permanent public certificate", text=False,
        ).stdout
        if not certificate:
            raise SigningError("Permanent public certificate export returned no data.")
        key_digest = verify_fingerprint(hashlib.sha256(certificate).hexdigest())
        metadata["certificate_sha256"] = key_digest
        output = Path("signed")
        output.mkdir()
        for apk in source_apks:
            aligned = Path(os.environ["RUNNER_TEMP"]) / apk.name
            run_checked([str(tools / "zipalign"), "-P", "16", "-f", "4", str(apk), str(aligned)], "Align unsigned APK")
            target = output / apk.name.replace("app-", f"Nalaro-Seller-Center-{version}-", 1)
            run_checked(
                [str(tools / "apksigner"), "sign", "--ks", str(key), "--ks-key-alias",
                 os.environ["ANDROID_KEY_ALIAS"], "--ks-pass", "env:ANDROID_KEYSTORE_PASSWORD",
                 "--key-pass", "env:ANDROID_KEY_PASSWORD", "--out", str(target), str(aligned)],
                "Sign release APK",
            )
            verified = run_checked(
                [str(tools / "apksigner"), "verify", "--verbose", "--print-certs", str(target)],
                "Verify APK cryptographic signature",
            )
            java_digest = verify_apk_with_java(classpath, target)
            digest = verify_signer_identity(java_digest, verified.stdout, verified.stderr, key_digest)
            if apk_badging(tools, target) != observed[apk.name]:
                raise SigningError("Signed APK identity or version differs from its verified unsigned source.")
            metadata["apks"].append({
                "file": target.name,
                "version": version,
                "version_code": build,
                "bytes": target.stat().st_size,
                "sha256": sha256_file(target),
                "certificate_sha256": digest,
            })
            print(f"Verified permanent signature: {target.name}")
        if len(metadata["apks"]) != len(source_apks):
            raise SigningError("Expected every source APK to be signed.")
        (output / "RELEASE.json").write_text(json.dumps(metadata, indent=2) + "\n")
        (output / "README.txt").write_text(
            "NALARO SELLER CENTER RELEASE\n"
            "Pilih APK sesuai arsitektur perangkat untuk ukuran lebih kecil, atau universal jika arsitektur tidak diketahui.\n"
            "APK ditandatangani menggunakan kunci permanen pada repository secrets.\n"
            "APK lama dengan sertifikat berbeda tidak dapat diperbarui langsung; simpan draft lokal sebelum mengganti instalasi.\n"
            "Pembaruan otomatis Shorebird memerlukan APK baseline Shorebird.\n"
        )
    finally:
        if created:
            key.unlink(missing_ok=True)
        verifier_dir.cleanup()


if __name__ == "__main__":
    try:
        main()
    except SigningError as exc:
        raise SystemExit(str(exc)) from None
    except Exception:
        # Never print an unexpected traceback or subprocess argv containing an
        # alias, password, token or private signing material.
        raise SystemExit("Signing aborted: unexpected local configuration, input or filesystem error.") from None
