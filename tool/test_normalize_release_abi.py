import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from normalize_release_abi import normalize_apks
from sign_release_apks import UNIVERSAL_ABIS, UNIVERSAL_NAME

LIBS = ("libflutter.so", "libapp.so", "libplugin.so")


class NormalizeAbiTest(unittest.TestCase):
    def make_apks(self, directory):
        with ZipFile(directory / UNIVERSAL_NAME, "w") as archive:
            for abi in UNIVERSAL_ABIS:
                for lib in LIBS:
                    archive.writestr(f"lib/{abi}/{lib}", b"fixture")
        for abi in UNIVERSAL_ABIS:
            path = directory / f"app-{abi}-release.apk"
            with ZipFile(path, "w") as archive:
                archive.writestr("AndroidManifest.xml", b"original-manifest")
                for lib in LIBS:
                    archive.writestr(f"lib/{abi}/{lib}", b"fixture")
                for other in UNIVERSAL_ABIS - {abi}:
                    archive.writestr(f"lib/{other}/libplugin.so", b"extra")

    def test_normalizes_only_non_target_plugin_libraries(self):
        with TemporaryDirectory() as temporary:
            directory = Path(temporary)
            self.make_apks(directory)
            universal = (directory / UNIVERSAL_NAME).read_bytes()
            normalize_apks(directory)
            self.assertEqual((directory / UNIVERSAL_NAME).read_bytes(), universal)
            for abi in UNIVERSAL_ABIS:
                with ZipFile(directory / f"app-{abi}-release.apk") as archive:
                    self.assertEqual(archive.read("AndroidManifest.xml"), b"original-manifest")
                    self.assertEqual(set(archive.namelist()), {"AndroidManifest.xml"} | {f"lib/{abi}/{lib}" for lib in LIBS})

    def test_refuses_extra_flutter_abi(self):
        with TemporaryDirectory() as temporary:
            directory = Path(temporary)
            self.make_apks(directory)
            with ZipFile(directory / "app-arm64-v8a-release.apk", "a") as archive:
                archive.writestr("lib/x86_64/libapp.so", b"wrong-target")
            with self.assertRaises(ValueError):
                normalize_apks(directory)


if __name__ == "__main__":
    unittest.main()
