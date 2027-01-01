"""Configure public Firebase Android resources and notification desugaring.

Run only after flutter create generated the native Gradle project. No server
credentials or signing materials are part of this setup.
"""
import json
import os
from pathlib import Path
import re
import xml.etree.ElementTree as ET

PROJECT = "nalarostore"
SENDER = "195576574363"
RESOURCE_NAME = "nalaro_firebase.xml"
PACKAGE_NAME = "digital.nalaro.nalaro_seller_center"


def configure_gradle(source: str) -> str:
    enabled = "isCoreLibraryDesugaringEnabled = true"
    dependency = 'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")'
    if enabled not in source:
        marker = "compileOptions {"
        if source.count(marker) != 1:
            raise ValueError("Expected generated Kotlin DSL compileOptions.")
        source = source.replace(marker, marker + "\n        " + enabled)
    if dependency not in source:
        source += "\n\ndependencies {\n    " + dependency + "\n}\n"
    return source


def firebase_resources(app_id: str, api_key: str) -> str | None:
    if not app_id and not api_key:
        return None
    if not re.fullmatch(r"1:" + SENDER + r":android:[a-fA-F0-9]+", app_id):
        raise ValueError("Missing or invalid native Firebase Android app ID for Nalaro Store.")
    if not re.fullmatch(r"AIza[\w-]{20,80}", api_key):
        raise ValueError("Missing or invalid public Android Firebase API key.")
    result = ET.Element("resources")
    for name, value in {
        "google_app_id": app_id,
        "gcm_defaultSenderId": SENDER,
        "google_api_key": api_key,
        "project_id": PROJECT,
        "google_storage_bucket": f"{PROJECT}.firebasestorage.app",
    }.items():
        ET.SubElement(result, "string", name=name, translatable="false").text = value
    ET.indent(result, space="    ")
    return ET.tostring(result, encoding="unicode") + "\n"



def resolve_sdk_config(root: Path, app_id: str, api_key: str) -> tuple[str, str]:
    # Explicit CI variables may override the public Android SDK configuration.
    # A partial override is rejected, not silently mixed with another key.
    app_id, api_key = app_id.strip(), api_key.strip()
    if app_id or api_key:
        firebase_resources(app_id, api_key)
        return app_id, api_key
    path = root / "config/firebase-android.public.json"
    if not path.exists():
        return "", ""
    try:
        data = json.loads(path.read_text())
        if set(data) != {"project_id", "project_number", "package_name", "app_id", "api_key"}:
            raise ValueError("Unexpected Android SDK configuration fields.")
        if (data["project_id"], data["project_number"], data["package_name"]) != (PROJECT, SENDER, PACKAGE_NAME):
            raise ValueError("Android SDK configuration belongs to another project or package.")
        if not isinstance(data["app_id"], str) or not isinstance(data["api_key"], str):
            raise ValueError("Invalid Android SDK identifiers.")
        if not firebase_resources(data["app_id"], data["api_key"]):
            raise ValueError("Missing Android SDK identifiers.")
        return data["app_id"], data["api_key"]
    except (TypeError, KeyError, json.JSONDecodeError) as error:
        raise ValueError("Invalid public Android SDK configuration.") from error


def configure(root: Path, app_id: str, api_key: str):
    app = root / "android/app"
    gradle = app / "build.gradle.kts"
    resource = app / "src/main/res/values" / RESOURCE_NAME
    values = firebase_resources(app_id.strip(), api_key.strip())
    if values is None and resource.exists():
        raise ValueError("Existing custom FCM resource detected but build variables absent.")
    gradle.write_text(configure_gradle(gradle.read_text()))
    if values is not None:
        resource.parent.mkdir(parents=True, exist_ok=True)
        resource.write_text(values)
    return values is not None


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    try:
        app_id, api_key = resolve_sdk_config(root, os.getenv("FIREBASE_ANDROID_APP_ID", ""), os.getenv("FIREBASE_ANDROID_API_KEY", ""))
        configured = configure(root, app_id, api_key)
    except ValueError as error:
        raise SystemExit(str(error))
    print("Firebase Android push configured." if configured else "Firebase Android push unavailable (native app configuration not supplied).")
