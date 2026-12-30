import plistlib
from pathlib import Path
import tempfile
import unittest
import zipfile

from apple_build import inspect_app, pick_phone, verify_archive


class BuildChecks(unittest.TestCase):
    def test_choose_an_available_phone_on_the_newest_runtime(self):
        phones = [{"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
                   "isAvailable": True}]
        info = {
            "runtimes": [
                {"identifier": "test.iOS-18-5", "version": "18.5", "isAvailable": True},
                {"identifier": "test.iOS-26-2", "version": "26.2", "isAvailable": True},
                {"identifier": "test.iOS-27-0", "version": "27.0", "isAvailable": False},
            ],
            "devices": {"test.iOS-18-5": phones, "test.iOS-26-2": phones},
            "devicetypes": [],
        }
        self.assertEqual(pick_phone(info), (phones[0]["deviceTypeIdentifier"], "test.iOS-26-2"))
        info["devices"] = {}
        info["devicetypes"] = [
            {"identifier": "test.iPhone-15", "minRuntimeVersion": 17 << 16},
            {"identifier": "test.iPhone-20", "minRuntimeVersion": 27 << 16},
        ]
        self.assertEqual(pick_phone(info), ("test.iPhone-15", "test.iOS-26-2"))
        info["devicetypes"] = []
        with self.assertRaises(ValueError):
            pick_phone(info)

    @staticmethod
    def _info():
        return {
            "CFBundleDisplayName": "同频",
            "CFBundleExecutable": "Runner",
            "CFBundleIdentifier": "test.airsub",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "NSCameraUsageDescription": "camera",
            "NSLocalNetworkUsageDescription": "local network",
        }

    def test_unsigned_device_app_structure(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Runner.app"
            app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps(self._info()))
            for relative in ("Runner", "Frameworks/App.framework/App", "Frameworks/Flutter.framework/Flutter",
                             "Frameworks/App.framework/flutter_assets/AssetManifest.bin", "PrivacyInfo.xcprivacy"):
                path = app / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"test fixture")
            identity, files = inspect_app(app, "test.airsub")
            self.assertEqual((identity, len(files)), ("test.airsub", 3))
            with self.assertRaises(ValueError):
                inspect_app(app, "other.app")
            (app / "embedded.mobileprovision").touch()
            with self.assertRaises(ValueError):
                inspect_app(app)

    def test_package_fails_closed_for_signing_material_and_bad_executables(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "layout-test.zip"

            def write(allowed=True, profile=False, simulator=False):
                info = self._info()
                if simulator:
                    info["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
                root = "Payload/Runner.app/"
                with zipfile.ZipFile(path, "w") as archive:
                    archive.writestr(root + "Info.plist", plistlib.dumps(info))
                    if profile:
                        archive.writestr(root + "embedded.mobileprovision", b"fixture")
                    for name in ("Runner", "Frameworks/App.framework/App", "Frameworks/Flutter.framework/Flutter"):
                        data = zipfile.ZipInfo(root + name)
                        data.external_attr = (0o100755 if allowed else 0o100644) << 16
                        archive.writestr(data, b"layout fixture")

            write()
            verify_archive(path, "test.airsub")
            for change in ({"allowed": False}, {"profile": True}, {"simulator": True}):
                write(**change)
                with self.assertRaises(ValueError):
                    verify_archive(path, "test.airsub")


if __name__ == "__main__":
    unittest.main()
