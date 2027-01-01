"""Collect or verify local AirSub packages. This tool never contacts GitHub."""
import argparse
import hashlib
from io import BytesIO
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile

from ios.apple_build import APP_BINARIES, check, verify_archive

ROOT = Path(__file__).resolve().parents[1]
VERSION = re.compile(r"^version:\s*([\w.-]+)\+(\d+)\s*$", re.MULTILINE)
MANIFEST = "SHA256SUMS.txt"
PLATFORMS = ("Android", "Windows", "iOS", "Linux")
MACHINES = {"armeabi-v7a": 40, "arm64-v8a": 183, "x86_64": 62}
APK_INPUTS = {
    "armeabi-v7a": "app-armeabi-v7a-release.apk",
    "arm64-v8a": "app-arm64-v8a-release.apk",
    "all": "app-release.apk",
}
ABI_OFFSETS = {"armeabi-v7a": 1000, "arm64-v8a": 2000, "all": 0}


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as data:
        for block in iter(lambda: data.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()


def line(path):
    return f"{digest(path)}  {path.name}\n"


def check_sidecar(path):
    sidecar = path.with_name(path.name + ".sha256")
    check(sidecar.read_text("utf-8") == line(path), f"SHA-256 mismatch: {path.name}")


def check_elf(data, machine, name):
    bits = 1 if machine == 40 else 2
    check(data[:6] == b"\x7fELF" + bytes([bits, 1]) and
          struct.unpack_from("<H", data, 18)[0] == machine, f"Wrong ELF target: {name}")


def check_pe(data, arch, name):
    check(data[:2] == b"MZ", f"Not a Windows binary: {name}")
    offset = struct.unpack_from("<I", data, 60)[0]
    machine = {"x64": 0x8664, "arm64": 0xAA64}[arch]
    check(data[offset:offset + 4] == b"PE\0\0" and
          struct.unpack_from("<H", data, offset + 4)[0] == machine and
          struct.unpack_from("<H", data, offset + 24)[0] == 0x20B, f"Wrong PE target: {name}")


def windows_payload(image):
    """Read the sole length-prefixed .NET resource without running the EXE.

    PE32+ data directory 14 points to the CLR header. Its Resources entry
    identifies the payload even when the launcher has an icon or signature
    following it. An unrelated ZIP appended to the executable is ignored.
    """
    pe, = struct.unpack_from("<I", image, 60)
    count, = struct.unpack_from("<H", image, pe + 6)
    optional = pe + 24
    header_size, = struct.unpack_from("<H", image, pe + 20)
    check(header_size >= 112 + 15 * 8, "Missing CLR data directory")

    def locate(rva, size):
        for i in range(count):
            section = optional + header_size + i * 40
            address, length, raw = struct.unpack_from("<III", image, section + 12)
            delta = rva - address
            if 0 <= delta and delta + size <= length and raw + delta + size <= len(image):
                return raw + delta
        raise ValueError("Invalid Windows resource range")

    clr_rva, clr_size = struct.unpack_from("<II", image, optional + 112 + 14 * 8)
    check(clr_size >= 32, "Missing CLR header")
    rva, size = struct.unpack_from("<II", image, locate(clr_rva, clr_size) + 24)
    check(size > 4, "Missing embedded Windows runtime")
    start = locate(rva, size)
    length, = struct.unpack_from("<I", image, start)
    check(0 < length <= size - 4 and image[start + 4:start + 8] == b"PK\x03\x04",
          "Invalid embedded Windows runtime")
    return BytesIO(image[start + 4:start + 4 + length])


def check_windows(exe, arch):
    launcher = exe.read_bytes()
    check_pe(launcher, arch, exe.name)
    with ZipFile(windows_payload(launcher)) as archive:
        check(archive.testzip() is None, f"Damaged embedded runtime: {exe.name}")
        required = {"airsub.exe", "airsub_tray.exe", "airsub_tray.dll", "flutter_windows.dll",
                    "data/app.so", "data/icudtl.dat", "data/flutter_assets/AssetManifest.bin",
                    "vcruntime140.dll", "msvcp140.dll"}
        missing = required.difference(archive.namelist())
        check(not missing, f"Missing Windows files: {sorted(missing)}")
        for name in archive.namelist():
            if name.lower().endswith((".exe", ".dll")):
                with archive.open(name) as entry:
                    check_pe(entry.read(4096), arch, name)
        with archive.open("data/app.so") as entry:
            check_elf(entry.read(64), 62 if arch == "x64" else 183, "data/app.so")


def check_android_build(path, version, build, variant):
    # Run the platform tools only at import time. Verification of the assembled
    # directory requires just Python, including on a machine without the SDK.
    home = os.getenv("ANDROID_HOME") or os.getenv("ANDROID_SDK_ROOT")
    suffix = ".exe" if os.name == "nt" else ""
    tools = Path(home) / "build-tools" if home else None
    versions = [p for p in tools.iterdir() if re.fullmatch(r"\d+\.\d+\.\d+", p.name)
                and (p / ("aapt2" + suffix)).is_file()
                and (p / "lib/apksigner.jar").is_file()] if tools and tools.is_dir() else []
    if not versions:
        print("Android SDK not found. Verify the APK version and test signature separately.",
              file=sys.stderr)
        return
    sdk = max(versions, key=lambda p: tuple(map(int, p.name.split("."))))
    java_home = os.getenv("JAVA_HOME")
    java = Path(java_home) / "bin" / ("java" + suffix) if java_home else "java"
    manifest = subprocess.check_output(
        [sdk / ("aapt2" + suffix), "dump", "badging", path],
        encoding="utf-8", errors="replace")
    # Flutter's split-per-ABI builds can apply a 1000/2000 versionCode offset.
    allowed = {int(build), int(build) + ABI_OFFSETS[variant]}
    check(any(manifest.startswith(
        f"package: name='dev.airsub.airsub' versionCode='{code}' versionName='{version}'")
        for code in allowed), "Android package name or version mismatch")
    signer = subprocess.check_output(
        [java, "-jar", sdk / "lib/apksigner.jar", "verify", "--print-certs", path],
        encoding="utf-8", errors="replace")
    check("CN=Android Debug" in signer, "Expected an Android debug certificate")
    thumbprint = re.search(r"certificate SHA-256 digest: ([\da-fA-F]{64})", signer)
    check(thumbprint, "Missing APK signing certificate digest")
    return thumbprint.group(1).lower()


def check_apk(path, variant):
    with ZipFile(path) as apk:
        check(apk.testzip() is None, "Damaged Android APK")
        for name in ("AndroidManifest.xml", "classes.dex", "assets/flutter_assets/AssetManifest.bin"):
            check(apk.getinfo(name).file_size > 0, f"Empty APK entry: {name}")
        actual = {name.split("/")[1] for name in apk.namelist()
                  if name.startswith("lib/") and name.endswith(".so")}
        required = set(MACHINES) if variant == "all" else {variant}
        check(actual == required, f"Wrong APK ABIs for {variant}: {sorted(actual)}")
        for abi in required:
            machine = MACHINES[abi]
            for lib in ("libflutter.so", "libapp.so"):
                with apk.open(f"lib/{abi}/{lib}") as entry:
                    check_elf(entry.read(64), machine, f"{abi}/{lib}")


def check_ipa(path, version, build):
    verify_archive(path, "dev.airsub.airsub")
    with ZipFile(path) as ipa:
        root = "Payload/Runner.app/"
        info = plistlib.loads(ipa.read(root + "Info.plist"))
        check(info["CFBundleShortVersionString"] == version and info["CFBundleVersion"] == build,
              "IPA version differs from pubspec.yaml")
        check(not any(n.startswith(root + "_CodeSignature/") for n in ipa.namelist()),
              "Expected an unsigned Runner.app")
        for name in APP_BINARIES:
            with ipa.open(root + name) as entry:
                header = entry.read(4096)
            if header[:4] in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
                stride = 20 if header[3] == 0xBE else 32
                count = struct.unpack_from(">I", header, 4)[0]
                cpus = {struct.unpack_from(">I", header, 8 + i * stride)[0]
                        for i in range(min(count, 32))}
            else:
                check(header[:4] == b"\xcf\xfa\xed\xfe", f"Not a Mach-O executable: {name}")
                cpus = {struct.unpack_from("<I", header, 4)[0]}
            check(0x0100000C in cpus, f"No arm64 slice: {name}")


def collect_debug(args, prefix, version, build):
    """Validate the same binaries as release builds without distributing metadata."""
    dist = ROOT / "dist"
    dest = dist / "Debug"
    check(dest.resolve().parent == dist.resolve(), "Unexpected Debug directory link")
    sources = {}
    for arch in ("x64", "arm64"):
        name = f"{prefix}-windows-{arch}.exe"
        folder = getattr(args, f"windows_{arch}") or dest
        sources[name] = folder / name
        check_windows(sources[name], arch)

    name = f"{prefix}-android-all-test.apk"
    apk = args.android_dir / APK_INPUTS["all"] if args.android_dir else dest / name
    check_apk(apk, "all")
    check_android_build(apk.resolve(), version, build, "all")
    sources[name] = apk

    name = f"{prefix}-ios-arm64-unsigned.ipa"
    sources[name] = args.ios_unsigned or dest / name
    check_ipa(sources[name], version, build)
    for source in sources.values():
        if source.with_name(source.name + ".sha256").is_file():
            check_sidecar(source)
    # Fail safely if the folder has additional files for this version.
    # Never remove earlier builds or unrelated local files.
    if dest.exists():
        extras = {f.name for f in dest.glob(f"{prefix}-*")} - sources.keys()
        check(not extras, f"Unexpected test outputs: {sorted(extras)}")
    if not args.check:
        dest.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=dist) as directory:
            stage = Path(directory)
            for filename, source in sources.items():
                target = dest / filename
                check(target.resolve().parent == dest.resolve(), "Unexpected test package link")
                if source.resolve() == target.resolve():
                    continue
                temporary = stage / filename
                shutil.copyfile(source, temporary)
                check(digest(temporary) == digest(source), f"Copy mismatch: {filename}")
            for temporary in stage.iterdir():
                temporary.replace(dest / temporary.name)
    print(f"Verified {len(sources)} test packages in {dest}")


def collect(args):
    match = VERSION.search((ROOT / "pubspec.yaml").read_text("utf-8"))
    check(match, "Expected a version and build number in pubspec.yaml")
    version, build = match.groups()
    prefix = f"AirSub-v{version}"
    if args.debug:
        return collect_debug(args, prefix, version, build)
    dest = ROOT / "dist" / "Release" / f"v{version}"
    files = {}
    for arch in ("x64", "arm64"):
        folder = getattr(args, f"windows_{arch}") or dest / "Windows"
        exe = folder / f"{prefix}-windows-{arch}.exe"
        check_sidecar(exe)
        check_windows(exe, arch)
        files["Windows/" + exe.name] = exe

    certificates = set()
    for variant, filename in APK_INPUTS.items():
        relative = f"Android/{prefix}-android-{variant}-test.apk"
        path = args.android_dir / filename if args.android_dir else dest / relative
        if not args.android_dir or path.with_name(path.name + ".sha256").exists():
            check_sidecar(path)
        if args.android_dir:
            certificates.add(check_android_build(path.resolve(), version, build, variant))
        check_apk(path, variant)
        files[relative] = path
    check(len(certificates) <= 1, "The Android variants use different signing certificates")

    relative = f"iOS/{prefix}-ios-arm64-unsigned.ipa"
    ipa = args.ios_unsigned or dest / relative
    check_sidecar(ipa)
    check_ipa(ipa, version, build)
    files[relative] = ipa

    hashes = {key: digest(files[key]) for key in sorted(files)}
    manifest = "".join(f"{value}  {key}\n" for key, value in hashes.items()).encode("ascii")
    if args.check:
        check((dest / MANIFEST).read_bytes() == manifest, "SHA256SUMS.txt is stale")
        for folder in PLATFORMS:
            check((dest / folder).is_dir(), f"Missing platform folder {folder}")
    else:
        dest.mkdir(parents=True, exist_ok=True)
        for folder in PLATFORMS:
            target = dest / folder
            check(target.resolve().parent == dest.resolve(), "Unexpected platform link")
            target.mkdir(exist_ok=True)
        # Sidecars are relative to their own folder; the joint manifest is
        # relative to the version directory. Never clean or overwrite Linux.
        with tempfile.TemporaryDirectory(dir=dest) as directory:
            stage = Path(directory)
            for key, path in files.items():
                package = stage / key
                package.parent.mkdir(exist_ok=True)
                if path.resolve() != (dest / key).resolve():
                    shutil.copyfile(path, package)
                    check(digest(package) == hashes[key], f"Copy mismatch: {key}")
                local = f"{hashes[key]}  {package.name}\n"
                package.with_name(package.name + ".sha256").write_bytes(local.encode("ascii"))
            for path in list(stage.glob("*/*")):
                path.replace(dest / path.relative_to(stage))
            (stage / MANIFEST).write_bytes(manifest)
            (stage / MANIFEST).replace(dest / MANIFEST)
    print(f"Verified {len(files)} packages in {dest}")
    print(manifest.decode("ascii"), end="")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--debug", action="store_true",
                        help="place only the four test packages directly in dist/Debug")
    parser.add_argument("--windows-x64", type=Path, help="directory containing x64 files and digests")
    parser.add_argument("--windows-arm64", type=Path, help="directory containing ARM64 files and digests")
    parser.add_argument("--android-dir", type=Path, help="Flutter APK directory (only app-release.apk for --debug)")
    parser.add_argument("--ios-unsigned", type=Path, help="unsigned IPA beside its SHA-256 sidecar")
    parser.add_argument("--check", action="store_true", help="check the assembled directory without writing")
    args = parser.parse_args()
    if args.check and any((args.windows_x64, args.windows_arm64, args.android_dir, args.ios_unsigned)):
        parser.error("--check only reads existing packages in dist")
    try:
        collect(args)
    except (OSError, ValueError, KeyError, BadZipFile, struct.error, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
