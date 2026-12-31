"""Local helpers used by the manually launched macOS build. Standard library only."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile


APP_BINARIES = ("Runner", "Frameworks/App.framework/App", "Frameworks/Flutter.framework/Flutter")


def check(condition, message):
    if not condition:
        raise ValueError(message)


def pick_phone(catalog):
    """Reuse a supported model and runtime combination, never an existing device."""
    devices = catalog.get("devices", {})
    runtimes = [
        item for item in catalog["runtimes"]
        if item.get("isAvailable") and ".iOS-" in item["identifier"]
    ]
    runtimes.sort(key=lambda r: tuple(int(n) for n in r["version"].split(".")), reverse=True)
    for item in runtimes:
        runtime = item["identifier"]
        if int(item["version"].split(".")[0]) < 15:
            continue
        for phone in devices.get(runtime, []):
            model = phone.get("deviceTypeIdentifier", "")
            if phone.get("isAvailable") and ".iPhone-" in model:
                return model, runtime
        # Some clean images have a runtime but no pre-created simulator.
        for model in reversed(catalog["devicetypes"]):
            if ".iPhone-" not in model["identifier"]:
                continue
            parts = [int(n) for n in item["version"].split(".")]
            major, minor, patch = (parts + [0, 0])[:3]
            version = (major << 16) | (minor << 8) | patch
            if model.get("minRuntimeVersion", 0) <= version <= model.get("maxRuntimeVersion", 0xFFFFFFFF):
                return model["identifier"], runtime
    raise ValueError("No supported iPhone simulator runtime installed")


def check_permissions(info):
    for key in ("NSCameraUsageDescription", "NSLocalNetworkUsageDescription"):
        check(info.get(key), f"Missing {key}")
    services = info.get("NSBonjourServices")
    check(isinstance(services, list) and "_airsub._tcp" in services,
          "Missing AirSub type in NSBonjourServices")


def inspect_app(app, expected_id=None):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    bundle = info["CFBundleIdentifier"]
    check(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle), "Invalid bundle identifier")
    if expected_id:
        check(bundle == expected_id, "Unexpected bundle identifier")
    check_permissions(info)
    check(info.get("CFBundleDisplayName") == "同频", "Wrong client name")
    check(info.get("CFBundleExecutable") == "Runner", "Unexpected executable")
    check(not (app / "embedded.mobileprovision").exists(), "Unexpected provisioning profile")
    check(not (app / "_CodeSignature").exists(), "Expected an unsigned application")
    check((app / "PrivacyInfo.xcprivacy").is_file(), "Privacy manifest was not bundled")
    assets = app / "Frameworks/App.framework/flutter_assets"
    check((assets / "AssetManifest.bin").is_file(), "Flutter asset manifest was not bundled")
    check(not (assets / "assets/airsub-emoji.ttf").exists(),
          "iOS must not bundle the desktop bitmap emoji font")
    manifest = assets / "FontManifest.json"
    if manifest.is_file():
        check(all(font.get("family") != "AirSub Emoji"
                  for font in json.loads(manifest.read_text("utf8"))),
              "iOS must not register the desktop bitmap emoji font")
    binaries = [app / name for name in APP_BINARIES]
    for binary in binaries:
        check(binary.is_file() and binary.stat().st_size > 0, f"Missing binary {binary.name}")
    return bundle, binaries


def verify_arm64(binary):
    # Apple's lipo treats every value following -verify_arch as another
    # architecture, including a file path if it is placed at the end.
    subprocess.run(["xcrun", "lipo", str(binary), "-verify_arch", "arm64"], check=True)


def prepare_executables(staged_app):
    # Unsigned Flutter AOT libraries can be emitted as 0644. Normalize only
    # the three verified executables inside our temporary Payload copy.
    root = staged_app.resolve(strict=True)
    for relative in APP_BINARIES:
        binary = root / relative
        check(binary.resolve(strict=True) == binary and binary.is_file(),
              f"Expected a regular executable in Payload: {relative}")
        binary.chmod(0o755)


def archive(app, output, expected_id=None):
    check(app.name == "Runner.app", "Expected the iPhoneOS Runner.app")
    package_id, binaries = inspect_app(app, expected_id)
    check(sys.platform == "darwin", "Packaging requires an Xcode macOS host")
    platforms = plistlib.loads((app / "Info.plist").read_bytes()).get("CFBundleSupportedPlatforms", [])
    check("iPhoneOS" in platforms, "The simulator app cannot be packaged for an iPhone")
    for binary in binaries:
        verify_arm64(binary)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix="unsigned-") as folder:
        stage = Path(folder)
        payload = stage / "Payload"
        payload.mkdir()
        temp = stage / "unsigned.ipa"
        staged_app = payload / app.name
        subprocess.run(["ditto", "--norsrc", str(app), str(staged_app)], check=True)
        prepare_executables(staged_app)
        subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", str(payload), str(temp)], check=True)
        verify_archive(temp, package_id)
        os.replace(temp, output)
    digest = hashlib.sha256()
    with output.open("rb") as ipa:
        for chunk in iter(lambda: ipa.read(1024 * 1024), b""):
            digest.update(chunk)
    output.with_suffix(".ipa.sha256").write_text(f"{digest.hexdigest()}  {output.name}\n", encoding="utf-8")
    print(f"Unsigned {package_id} package verified at {output}")


def verify_archive(path, bundle):
    with zipfile.ZipFile(path) as package:
        check(package.testzip() is None, "IPA checksum mismatch")
        root = "Payload/Runner.app/"
        for name in package.namelist():
            check(name == "Payload/" or (name.startswith(root) and ".." not in name.split("/")),
                  f"Unexpected path {name}")
            check(not name.endswith((".mobileprovision", ".p12", ".p8")), "Unexpected signing material")
        info = plistlib.loads(package.read(root + "Info.plist"))
        check_permissions(info)
        check(info.get("CFBundleIdentifier") == bundle, "IPA identifier mismatch")
        check("iPhoneOS" in info.get("CFBundleSupportedPlatforms", []), "Simulator binary in IPA")
        for binary in APP_BINARIES:
            entry = package.getinfo(root + binary)
            mode = entry.external_attr >> 16
            check(entry.file_size > 0 and stat.S_ISREG(mode) and mode & stat.S_IXUSR,
                  f"Invalid executable in IPA: {binary} ({entry.file_size} bytes, mode {mode:o})")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("phone")
    pack = commands.add_parser("package")
    pack.add_argument("app", type=Path)
    pack.add_argument("output", type=Path)
    pack.add_argument("--id", required=True)
    args = parser.parse_args()
    if args.command == "phone":
        print(*pick_phone(json.load(sys.stdin)))
    else:
        archive(args.app.resolve(), args.output.resolve(), args.id)


if __name__ == "__main__":
    main()
