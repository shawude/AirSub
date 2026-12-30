"""Offline regression tests for the local package collector."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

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

    def test_read_only_check_never_imports_files(self):
        with patch("sys.argv", ["packages.py", "--check", "--android-test", "other.apk"]), \
                patch.object(packages, "collect") as collect, patch("sys.stderr"):
            with self.assertRaises(SystemExit) as result:
                packages.main()
            self.assertEqual(result.exception.code, 2)
            collect.assert_not_called()


if __name__ == "__main__":
    unittest.main()
