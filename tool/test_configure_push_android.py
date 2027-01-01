import json
import tempfile
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

from configure_push_android import configure, configure_gradle, firebase_resources, resolve_sdk_config, RESOURCE_NAME

# Synthetic public-format values, not actual project configuration.
APP_ID = "1:195576574363:android:abcdef123456"
KEY = "AIza" + "X" * 35
GRADLE = 'android {\n    compileOptions {\n        sourceCompatibility = JavaVersion.VERSION_17\n    }\n}\n'


class FirebaseAndroidBuildTest(unittest.TestCase):
    def test_native_app_cannot_use_web_id_or_partial_config(self):
        self.assertIsNone(firebase_resources("", ""))
        for app_id, key in [("1:195576574363:web:abc", KEY), (APP_ID, ""), ("", KEY)]:
            with self.subTest(app_id=app_id), self.assertRaises(ValueError):
                firebase_resources(app_id, key)

    def test_public_resources_and_desugaring_are_deterministic(self):
        xml = ET.fromstring(firebase_resources(APP_ID, KEY))
        values = {node.get("name"): node.text for node in xml}
        self.assertEqual(values["google_app_id"], APP_ID)
        self.assertEqual(values["gcm_defaultSenderId"], "195576574363")
        self.assertEqual(values["project_id"], "nalarostore")
        self.assertEqual(configure_gradle(configure_gradle(GRADLE)), configure_gradle(GRADLE))

    def test_fallback_is_scoped_and_partial_override_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.assertEqual(resolve_sdk_config(root, "", ""), ("", ""))
            config = root / "config/firebase-android.public.json"
            config.parent.mkdir()
            values = {"project_id": "nalarostore", "project_number": "195576574363",
                      "package_name": "digital.nalaro.nalaro_seller_center",
                      "app_id": APP_ID, "api_key": KEY}
            config.write_text(json.dumps(values))
            self.assertEqual(resolve_sdk_config(root, "", ""), (APP_ID, KEY))
            with self.assertRaises(ValueError):
                resolve_sdk_config(root, APP_ID, "")
            config.write_text(json.dumps({**values, "package_name": "com.other.app"}))
            with self.assertRaises(ValueError):
                resolve_sdk_config(root, "", "")

    def test_build_without_config_does_not_write_default_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "android/app"
            app.mkdir(parents=True)
            (app / "build.gradle.kts").write_text(GRADLE)
            self.assertFalse(configure(root, "", ""))
            self.assertFalse((app / "src/main/res/values" / RESOURCE_NAME).exists())
            self.assertTrue(configure(root, APP_ID, KEY))
            self.assertTrue((app / "src/main/res/values" / RESOURCE_NAME).exists())
            with self.assertRaises(ValueError):
                configure(root, "", "")


if __name__ == "__main__":
    unittest.main()
