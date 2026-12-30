"""Validate Android public four-part version, independently increasing build code."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PACKAGE_ID = "digital.nalaro.nalaro_seller_center"


def parse_version(pubspec, app_config):
    carrier = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", pubspec, re.M)
    public = re.search(r"static const String appVersion\s*=\s*'(\d+\.\d+\.\d+\.\d+)'\s*;", app_config)
    if not carrier or not public:
        raise ValueError("Expected a three-part SemVer pubspec carrier and four-part AppConfig.appVersion.")
    name = public.group(1)
    code = int(carrier.group(2))
    if name.rsplit(".", 1)[0] != carrier.group(1):
        raise ValueError("First three public version components must match pubspec.yaml.")
    if not 9 <= code <= 2100000000:
        raise ValueError("Android versionCode must be at least 9 and within Android's release range.")
    if any(str(int(part)) != part for part in name.split(".")):
        raise ValueError("Version components must be canonical decimal integers.")
    return name, code


def verify_badging(badging, name, code):
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    if not package:
        raise ValueError("APK package/version metadata could not be read.")
    actual = (package.group(1), package.group(3), int(package.group(2)))
    if actual != (PACKAGE_ID, name, code):
        raise ValueError(f"APK package/version mismatch: expected {(PACKAGE_ID, name, code)}, got {actual}")
    return {"package": actual[0], "version_name": actual[1], "version_code": actual[2]}


def aapt_path():
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        raise ValueError("Android SDK path is unavailable.")
    candidates = list(Path(sdk).glob("build-tools/*/aapt"))
    if not candidates:
        raise ValueError("aapt is unavailable in Android SDK build-tools.")
    return max(candidates, key=lambda path: tuple(map(int, re.findall(r"\d+", path.parent.name))))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--github-env", action="store_true")
    parser.add_argument("--verify-apks", nargs="+", type=Path)
    parser.add_argument("--manifest", type=Path)
    args = parser.parse_args()
    name, code = parse_version(
        (ROOT / "pubspec.yaml").read_text(),
        (ROOT / "lib/core/config/app_config.dart").read_text(),
    )
    if args.verify_apks:
        aapt = aapt_path()
        apks = []
        for apk in args.verify_apks:
            badging = subprocess.check_output([str(aapt), "dump", "badging", str(apk)], text=True)
            metadata = verify_badging(badging, name, code)
            apks.append({"file": apk.name, **metadata})
            print(f"Verified {apk.name}: {name}+{code} ({PACKAGE_ID})")
        if args.manifest:
            args.manifest.write_text(json.dumps({"version_name": name, "version_code": code, "apks": apks}, indent=2) + "\n")
    elif args.github_env:
        print(f"ANDROID_RELEASE_NAME={name}")
        print(f"ANDROID_RELEASE_CODE={code}")
    else:
        print(f"{name}+{code}")


if __name__ == "__main__":
    main()
