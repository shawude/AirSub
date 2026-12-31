import os
import plistlib
import stat
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from apple_build import (APP_BINARIES, archive, inspect_app, pick_phone,
                         prepare_executables, verify_archive, verify_arm64)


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
            "NSBonjourServices": ["_airsub._tcp"],
        }

    def test_lipo_takes_input_before_the_architecture_list(self):
        binary = Path("/path with spaces/Runner.app/Runner")
        with patch("apple_build.subprocess.run") as execute:
            verify_arm64(binary)
            execute.assert_called_once_with(
                ["xcrun", "lipo", str(binary), "-verify_arch", "arm64"], check=True,
            )
            execute.side_effect = subprocess.CalledProcessError(1, "lipo")
            with self.assertRaises(subprocess.CalledProcessError):
                verify_arm64(binary)

    def test_staging_only_updates_required_executables(self):
        with tempfile.TemporaryDirectory() as folder:
            staged = Path(folder) / "Payload/Runner.app"
            for name in APP_BINARIES:
                binary = staged / name
                binary.parent.mkdir(parents=True, exist_ok=True)
                binary.write_bytes(b"binary")
                binary.chmod(0o644)
            asset = staged / "Info.plist"
            asset.write_bytes(b"resource")
            original_mode = asset.stat().st_mode
            prepare_executables(staged)
            self.assertEqual(asset.stat().st_mode, original_mode)
            for name in APP_BINARIES:
                self.assertEqual((staged / name).read_bytes(), b"binary")
                if os.name == "posix":
                    self.assertEqual(stat.S_IMODE((staged / name).stat().st_mode), 0o755)

    @unittest.skipUnless(sys.platform == "darwin", "Needs Xcode and ditto")
    def test_apple_tools_on_an_arm64_fixture(self):
        # Exercise the actual Xcode command, archive layout and permissions
        # before spending time booting the simulator. Nothing here is published.
        with tempfile.TemporaryDirectory(prefix="AirSub packaging ") as folder:
            root = Path(folder)
            app = root / "Runner.app"
            app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps(self._info()))
            (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps({}))
            manifest = app / "Frameworks/App.framework/flutter_assets/AssetManifest.bin"
            manifest.parent.mkdir(parents=True)
            manifest.write_bytes(b"test")
            obj = root / "arm64.o"
            subprocess.run(
                ["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios15.0",
                 "-x", "c", "-c", "-", "-o", str(obj)],
                input=b"int airsub_fixture(void) { return 0; }", check=True,
            )
            for name in ("Runner", "Frameworks/App.framework/App", "Frameworks/Flutter.framework/Flutter"):
                binary = app / name
                binary.parent.mkdir(parents=True, exist_ok=True)
                binary.write_bytes(obj.read_bytes())
                binary.chmod(0o644 if name == "Frameworks/App.framework/App" else 0o755)
            output = root / "layout-test.ipa"
            archive(app, output, "test.airsub")
            self.assertTrue(output.is_file())
            self.assertTrue(output.with_suffix(".ipa.sha256").is_file())
            original = app / "Frameworks/App.framework/App"
            self.assertEqual(stat.S_IMODE(original.stat().st_mode), 0o644)
            with zipfile.ZipFile(output) as ipa:
                entry = ipa.getinfo("Payload/Runner.app/Frameworks/App.framework/App")
                self.assertEqual(stat.S_IMODE(entry.external_attr >> 16), 0o755)
                self.assertEqual(ipa.read(entry), original.read_bytes())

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
            assets = app / "Frameworks/App.framework/flutter_assets"
            fonts = assets / "FontManifest.json"
            fonts.write_text('[{"family":"AirSub Emoji","fonts":[]}]', encoding="utf8")
            with self.assertRaisesRegex(ValueError, "register"):
                inspect_app(app)
            fonts.write_text('[{"family":"MaterialIcons","fonts":[]}]', encoding="utf8")
            bitmap = assets / "assets/airsub-emoji.ttf"
            bitmap.parent.mkdir()
            bitmap.touch()
            with self.assertRaisesRegex(ValueError, "bundle"):
                inspect_app(app)
            bitmap.unlink()
            (app / "embedded.mobileprovision").touch()
            with self.assertRaises(ValueError):
                inspect_app(app)

    def test_package_fails_closed_for_signing_material_and_bad_executables(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "layout-test.zip"

            def write(allowed=True, profile=False, simulator=False, nearby=True):
                info = self._info()
                if not nearby:
                    del info["NSBonjourServices"]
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
            for change in ({"allowed": False}, {"profile": True}, {"simulator": True},
                           {"nearby": False}):
                write(**change)
                with self.assertRaises(ValueError):
                    verify_archive(path, "test.airsub")


if __name__ == "__main__":
    unittest.main()
