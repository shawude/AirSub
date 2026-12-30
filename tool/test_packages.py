"""Offline regression tests for the local package collector."""
from pathlib import Path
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

    def test_verify_rejects_different_embedded_bundle(self):
        launcher = self.folder / "client.exe"
        bundle = self.folder / "client.zip"
        launcher.write_bytes(b"launcher and first archive")
        bundle.write_bytes(b"second archive")
        with patch.object(packages, "check_pe"), self.assertRaisesRegex(ValueError, "does not contain"):
            packages.check_windows(launcher, bundle, "x64")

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
        dest = self.folder / "dist/v1.2.3"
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
        inputs = [ipa]
        for arch, folder in (("x64", dest / "Windows"), ("arm64", self.folder)):
            for extension in ("exe", "zip"):
                name = f"AirSub-v1.2.3-windows-{arch}.{extension}"
                inputs.append(folder / name)
                expected.add("Windows/" + name)
        for file in inputs:
            file.write_bytes(file.name.encode("ascii"))
            file.with_name(file.name + ".sha256").write_bytes(packages.line(file).encode("ascii"))

        # Exercise the CLI with x64 already packaged locally, as in the build guide.
        with patch.object(packages, "ROOT", self.folder), patch("sys.stdout"), \
                patch.object(packages, "check_windows"), patch.object(packages, "check_ipa"), \
                patch.object(packages, "check_android_build", return_value="same-signer") as signer:
            with patch("sys.argv", ["packages.py", "--windows-arm64", str(self.folder),
                                    "--android-dir", str(self.folder), "--ios-unsigned", str(ipa)]):
                packages.main()
            with patch("sys.argv", ["packages.py", "--check"]):
                packages.main()
            self.assertEqual(signer.call_count, 3)
        self.assertEqual(marker.read_bytes(), b"keep")
        manifest = (dest / "SHA256SUMS.txt").read_text(encoding="ascii")
        self.assertEqual(manifest, "".join(f"{packages.digest(dest / name)}  {name}\n"
                                           for name in sorted(expected)))
        for name in expected:
            packages.check_sidecar(dest / name)

    def test_read_only_check_never_imports_files(self):
        with patch("sys.argv", ["packages.py", "--check", "--android-dir", "other"]), \
                patch.object(packages, "collect") as collect, patch("sys.stderr"):
            with self.assertRaises(SystemExit) as result:
                packages.main()
            self.assertEqual(result.exception.code, 2)
            collect.assert_not_called()


if __name__ == "__main__":
    unittest.main()
