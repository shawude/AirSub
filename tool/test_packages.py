"""Offline regression tests for the local package collector."""
from io import BytesIO
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import packages


class PackageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)

    def test_digest_binds_content_and_filename(self):
        package = self.folder / "example.zip"
        package.write_bytes(b"abc")
        self.assertEqual(packages.line(package),
                         "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  example.zip\n")
        digest = self.folder / "example.zip.sha256"
        digest.write_bytes(packages.line(package).encode("ascii"))
        packages.check_sidecar(package)
        package.write_bytes(b"abcd")
        with self.assertRaisesRegex(ValueError, "mismatch"):
            packages.check_sidecar(package)
        digest.write_text(packages.line(package).replace("example.zip", "other.zip"), encoding="ascii")
        with self.assertRaisesRegex(ValueError, "mismatch"):
            packages.check_sidecar(package)

    @staticmethod
    def windows_image(arch, resource=b""):
        # Minimal PE32+ fixture with one section, a CLR header and one resource.
        image = bytearray(1024 + len(resource))
        image[:2] = b"MZ"
        struct.pack_into("<I", image, 60, 128)
        machine = {"x64": 0x8664, "arm64": 0xaa64}[arch]
        struct.pack_into("<4sHH", image, 128, b"PE\0\0", machine, 1)
        struct.pack_into("<H2xH", image, 148, 240, 0x20b)
        struct.pack_into("<II", image, 152 + 112 + 14 * 8, 0x2000, 72)
        struct.pack_into("<III", image, 152 + 240 + 12, 0x2000, len(image) - 512, 512)
        struct.pack_into("<II", image, 512 + 24, 0x2100, len(resource) + 4)
        struct.pack_into("<I", image, 768, len(resource))
        image[772:772 + len(resource)] = resource
        return image

    def make_launcher(self, path, arch):
        resource = BytesIO()
        binary = self.windows_image(arch)
        machine = 62 if arch == "x64" else 183
        with ZipFile(resource, "w") as z:
            for entry in ["airsub.exe", "airsub_tray.exe", "airsub_tray.dll",
                          "flutter_windows.dll", "vcruntime140.dll", "msvcp140.dll"]:
                z.writestr(entry, binary)
            z.writestr("data/app.so", b"\x7fELF\x02\x01" + bytes(12) + struct.pack("<H", machine))
            z.writestr("data/icudtl.dat", b"fixture")
            z.writestr("data/flutter_assets/AssetManifest.bin", b"fixture")
        path.write_bytes(self.windows_image(arch, resource.getvalue()))

    def test_verify_extracts_runtime_from_clr_resource_without_a_zip_sidecar(self):
        exe = self.folder / "client.exe"
        self.make_launcher(exe, "arm64")
        packages.check_windows(exe, "arm64")
        with self.assertRaisesRegex(ValueError, "Wrong PE target"):
            packages.check_windows(exe, "x64")
        # A valid archive elsewhere in the file cannot hide a bad CLR resource.
        content = exe.read_bytes()
        exe.write_bytes(self.windows_image("arm64", b"broken") + content[772:])
        with self.assertRaisesRegex(ValueError, "Invalid embedded"):
            packages.check_windows(exe, "arm64")
        exe.write_bytes(content[:850])
        with self.assertRaisesRegex(ValueError, "resource range"):
            packages.check_windows(exe, "arm64")

    def test_rejects_corrupt_embedded_runtime_and_mismatched_machine(self):
        exe = self.folder / "client.exe"
        self.make_launcher(exe, "x64")
        data = bytearray(exe.read_bytes())
        data[data.index(b"fixture")] ^= 1
        exe.write_bytes(data)
        with self.assertRaisesRegex(ValueError, "Damaged embedded"):
            packages.check_windows(exe, "x64")
        self.make_launcher(exe, "x64")
        data = bytearray(exe.read_bytes())
        struct.pack_into("<H", data, 132, 0xaa64)
        exe.write_bytes(data)
        with self.assertRaisesRegex(ValueError, "Wrong PE target"):
            packages.check_windows(exe, "arm64")

    def test_rejects_wrong_flutter_snapshot_architecture(self):
        header = b"\x7fELF\x02\x01" + bytes(12) + (183).to_bytes(2, "little")
        packages.check_elf(header, 183, "app.so")
        with self.assertRaisesRegex(ValueError, "Wrong ELF target"):
            packages.check_elf(header, 62, "app.so")

    def make_apk(self, filename, *abis):
        path = self.folder / filename
        with ZipFile(path, "w") as apk:
            for name in ("AndroidManifest.xml", "classes.dex", "assets/flutter_assets/AssetManifest.bin"):
                apk.writestr(name, b"fixture")
            for abi in abis:
                bits, machine = {"armeabi-v7a": (1, 40), "arm64-v8a": (2, 183), "x86_64": (2, 62)}[abi]
                header = b"\x7fELF" + bytes([bits, 1]) + bytes(12) + machine.to_bytes(2, "little")
                for name in ("libapp.so", "libflutter.so"):
                    apk.writestr(f"lib/{abi}/{name}", header)
        return path

    def test_android_split_and_universal_packages_are_not_interchangeable(self):
        arm = self.make_apk("arm.apk", "arm64-v8a")
        universal = self.make_apk("all.apk", "armeabi-v7a", "arm64-v8a", "x86_64")
        packages.check_apk(arm, "arm64-v8a")
        packages.check_apk(universal, "all")
        for path, variant in ((arm, "all"), (arm, "armeabi-v7a"), (universal, "arm64-v8a")):
            with self.subTest(variant=variant), self.assertRaisesRegex(ValueError, "Wrong APK ABIs"):
                packages.check_apk(path, variant)

    def test_collect_platform_folders_and_verify_relative_checksums(self):
        (self.folder / "pubspec.yaml").write_text("version: 1.2.3+4\n", encoding="ascii")
        dest = self.folder / "dist/Release/v1.2.3"
        (dest / "Windows").mkdir(parents=True)
        (dest / "Linux").mkdir()
        marker = dest / "Linux/local.txt"
        marker.write_bytes(b"keep")
        self.make_apk("app-armeabi-v7a-release.apk", "armeabi-v7a")
        self.make_apk("app-arm64-v8a-release.apk", "arm64-v8a")
        self.make_apk("app-release.apk", "armeabi-v7a", "arm64-v8a", "x86_64")
        ipa = self.folder / "unsigned.ipa"
        expected = {"iOS/AirSub-v1.2.3-ios-arm64-unsigned.ipa"}
        expected.update(f"Android/AirSub-v1.2.3-android-{abi}-test.apk"
                        for abi in ("armeabi-v7a", "arm64-v8a", "all"))
        ipa.write_bytes(b"unsigned")
        inputs = [ipa]
        for arch, folder in (("x64", dest / "Windows"), ("arm64", self.folder)):
            name = f"AirSub-v1.2.3-windows-{arch}.exe"
            self.make_launcher(folder / name, arch)
            inputs.append(folder / name)
            expected.add("Windows/" + name)
        for file in inputs:
            file.with_name(file.name + ".sha256").write_bytes(packages.line(file).encode("ascii"))

        # Exercise the CLI with x64 already packaged locally, as in the build guide.
        with patch.object(packages, "ROOT", self.folder), patch("sys.stdout"), \
                patch.object(packages, "check_ipa"), \
                patch.object(packages, "check_android_build", return_value="same-signer") as signer:
            with patch("sys.argv", ["packages.py", "--windows-arm64", str(self.folder),
                                    "--android-dir", str(self.folder), "--ios-unsigned", str(ipa)]):
                packages.main()
            with patch("sys.argv", ["packages.py", "--check"]):
                packages.main()
            self.assertEqual(signer.call_count, 3)
        self.assertEqual(marker.read_bytes(), b"keep")
        self.assertEqual(len(expected), 6)
        self.assertFalse(list((dest / "Windows").glob("*.zip*")))
        manifest = (dest / "SHA256SUMS.txt").read_text(encoding="ascii")
        self.assertEqual(manifest, "".join(f"{packages.digest(dest / name)}  {name}\n"
                                           for name in sorted(expected)))
        for name in expected:
            packages.check_sidecar(dest / name)

    def test_debug_is_flat_universal_and_read_only_check_needs_no_sidecars(self):
        (self.folder / "pubspec.yaml").write_text("version: 1.2.3+4\n", encoding="ascii")
        dest = self.folder / "dist/Debug"
        dest.mkdir(parents=True)
        x64 = dest / "AirSub-v1.2.3-windows-x64.exe"
        arm = self.folder / "AirSub-v1.2.3-windows-arm64.exe"
        self.make_launcher(x64, "x64")
        self.make_launcher(arm, "arm64")
        self.make_apk("app-release.apk", "armeabi-v7a", "arm64-v8a", "x86_64")
        ipa = self.folder / "unsigned.ipa"
        ipa.write_bytes(b"unsigned")
        ipa.with_name(ipa.name + ".sha256").write_bytes(packages.line(ipa).encode("ascii"))
        with patch.object(packages, "ROOT", self.folder), patch("sys.stdout"), \
                patch.object(packages, "check_ipa"), patch.object(packages, "check_android_build") as signer:
            with patch("sys.argv", ["packages.py", "--debug", "--windows-arm64", str(self.folder),
                                    "--android-dir", str(self.folder), "--ios-unsigned", str(ipa)]):
                packages.main()
            expected = {x64.name, arm.name, "AirSub-v1.2.3-android-all-test.apk",
                        "AirSub-v1.2.3-ios-arm64-unsigned.ipa"}
            self.assertEqual(set(f.name for f in dest.iterdir()), expected)
            self.assertFalse((self.folder / "dist/Release").exists())
            before = {f.name: f.stat().st_mtime_ns for f in dest.iterdir()}
            with patch("sys.argv", ["packages.py", "--debug", "--check"]):
                packages.main()
            self.assertEqual({f.name: f.stat().st_mtime_ns for f in dest.iterdir()}, before)
            self.assertEqual([call.args[-1] for call in signer.call_args_list], ["all", "all"])
            self.make_apk("app-release.apk", "arm64-v8a")
            with patch("sys.argv", ["packages.py", "--debug", "--android-dir", str(self.folder)]), \
                    patch("sys.stderr"), self.assertRaises(SystemExit):
                packages.main()
            self.assertEqual({f.name: f.stat().st_mtime_ns for f in dest.iterdir()}, before)

    def test_read_only_check_never_imports_files(self):
        with patch("sys.argv", ["packages.py", "--check", "--android-dir", "other"]), \
                patch.object(packages, "collect") as collect, patch("sys.stderr"):
            with self.assertRaises(SystemExit) as result:
                packages.main()
            self.assertEqual(result.exception.code, 2)
            collect.assert_not_called()


if __name__ == "__main__":
    unittest.main()
