"""Normalize ABI-specific *unsigned* APKs and check plugin completeness.

An explicit Flutter target compiles the engine and app for that ABI, but
transitive Android plugin libraries can still be packaged for other ABIs.
Leaving any such extra library can cause Android to select an incomplete ABI.
Only remove non-target native library directories; zipalign and signing happen
later in the gated signing workflow.
"""
import os
from pathlib import Path
import sys
from tempfile import NamedTemporaryFile
from zipfile import ZipFile

from sign_release_apks import APK_NAMES, UNIVERSAL_NAME, FULL_RELEASE_NAMES, verify_release_abis


def normalize_apks(directory):
    paths = {path.name: path for path in Path(directory).glob("*-release.apk")}
    if set(paths) != FULL_RELEASE_NAMES:
        raise ValueError("Expected all four unsigned release APKs.")
    universal = paths[UNIVERSAL_NAME]
    verify_release_abis(universal)
    with ZipFile(universal) as archive:
        universal_members = set(archive.namelist())
    for name in sorted(APK_NAMES):
        path = paths[name]
        abi = name.removeprefix("app-").removesuffix("-release.apk")
        prefix = f"lib/{abi}/"
        tmp_path = None
        try:
            with ZipFile(path) as source:
                names = source.namelist()
                if len(names) != len(set(names)):
                    raise ValueError(f"Duplicate ZIP entries in {name}.")
                expected_native = {n for n in universal_members if n.startswith(prefix) and n.endswith(".so")}
                target_native = {n for n in names if n.startswith(prefix) and n.endswith(".so")}
                if not expected_native or target_native != expected_native:
                    raise ValueError(f"Target native libraries differ from universal APK in {name}.")
                extras = {n for n in names if n.startswith("lib/") and n != "lib/" and not n.startswith(prefix)}
                if any(n.endswith("/libapp.so") or n.endswith("/libflutter.so") for n in extras):
                    raise ValueError(f"Unexpected Flutter engine or app architecture in {name}.")
                if extras:
                    with NamedTemporaryFile(dir=path.parent, suffix=".apk", delete=False) as tmp:
                        tmp_path = Path(tmp.name)
                    with ZipFile(tmp_path, "w", allowZip64=True) as output:
                        output.comment = source.comment
                        for member in source.infolist():
                            if member.filename not in extras:
                                output.writestr(member, source.read(member))
            if tmp_path is not None:
                os.replace(tmp_path, path)
                print(f"Removed {len(extras)} non-target native plugin entries: {name}")
            verify_release_abis(path)
        finally:
            if tmp_path is not None:
                tmp_path.unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 tool/normalize_release_abi.py APK_DIRECTORY")
    normalize_apks(sys.argv[1])
