#!/bin/bash
# Run explicitly on a Mac. This script neither reads signing keys nor publishes.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "需要安装 Xcode 和 iOS Simulator 的 macOS 构建环境。" >&2
  exit 2
fi
# With no argument, check the client on a simulator as well as packaging it.
# GitHub invokes individual phases in the same checkout to show progress.
phase="${1:-all}"
export PYTHONDONTWRITEBYTECODE=1
out="$PWD/build/airsub-ios"
mkdir -p "$out"
scratch="$(mktemp -d "$PWD/build/airsub-check.XXXXXX")"
device=""
overlay="ios/Flutter/BuildOverride.xcconfig"
created_overlay=false
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device" >/dev/null 2>&1 || true
  fi
  if [[ "$created_overlay" == true ]]; then rm -f "$overlay"; fi
  if [[ "$scratch" == "$PWD/build/airsub-check."* ]]; then rm -rf "$scratch"; fi
}
trap cleanup EXIT

if [[ -n "${IOS_BUNDLE_ID:-}" ]]; then
  if [[ ! "$IOS_BUNDLE_ID" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]]; then
    echo "IOS_BUNDLE_ID 格式无效" >&2
    exit 2
  fi
  (set -C; printf 'AIRSUB_BUNDLE_ID = %s\n' "$IOS_BUNDLE_ID" > "$overlay")
  created_overlay=true
fi

prepare_build() {
  flutter --version
  xcodebuild -version
  python3 tool/prepare_emoji.py
  python3 -m unittest discover -s tool/ios -p 'test_*.py'
  plutil -lint ios/Runner/Info.plist ios/Runner/PrivacyInfo.xcprivacy
  flutter pub get
}

check_flutter() {
  flutter analyze --no-pub
  flutter test --no-pub --concurrency=1 --reporter=expanded
}

check_simulator() {
  # Select a runtime installed on this host. Create and remove only our test device.
  pair="$(xcrun simctl list -j | python3 tool/ios/apple_build.py phone)"
  read -r model runtime <<< "$pair"
  device="$(xcrun simctl create "AirSub-Check-$$" "$model" "$runtime")"
  xcrun simctl bootstatus "$device" -b
  flutter build ios --debug --simulator --no-pub --target=tool/ios/simulator_main.dart
  xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner \
    -configuration Debug -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO -derivedDataPath "$scratch/DerivedData" \
    -resultBundlePath "$scratch/RunnerTests.xcresult" \
    | tee "$out/RunnerTests.log"

  # Reinstall the debug build into an empty sandbox, then check a real cold launch.
  simapp="$PWD/build/ios/iphonesimulator/Runner.app"
  bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$simapp/Info.plist")"
  if [[ -n "${IOS_BUNDLE_ID:-}" && "$IOS_BUNDLE_ID" != "$bundle" ]]; then
    echo "模拟器应用标识与 IOS_BUNDLE_ID 不一致" >&2
    exit 1
  fi
  xcrun simctl uninstall "$device" "$bundle" >/dev/null 2>&1 || true
  xcrun simctl install "$device" "$simapp"
  launch="$(xcrun simctl launch "$device" "$bundle")"
  pid="${launch##* }"
  [[ "$pid" =~ ^[0-9]+$ ]]
  container="$(xcrun simctl get_app_container "$device" "$bundle" data)"
  home="$container/Library/Application Support/AirSub"
  for attempt in {1..45}; do
    kill -0 "$pid"
    if [[ -s "$home/vault.key" && -s "$home/history.vault" && -s "$home/ios-text-check.txt" ]]; then break; fi
    sleep 1
  done
  for theme in light dark; do
    xcrun simctl ui "$device" appearance "$theme"
    sleep 2
    kill -0 "$pid"
    xcrun simctl io "$device" screenshot "$out/iPhone-$theme.png"
  done
  if [[ ! -s "$home/vault.key" || ! -s "$home/history.vault" ]]; then
    echo "模拟器未能初始化受保护的存储" >&2
    exit 1
  fi
  if [[ ! -f "$home/ios-text-check.txt" || "$(cat "$home/ios-text-check.txt")" != ok ]]; then
    echo "iOS 文本渲染检查未通过" >&2
    if [[ -f "$home/ios-text-check.txt" ]]; then cat "$home/ios-text-check.txt" >&2; fi
    exit 1
  fi
  echo "iOS 渲染检查通过：明暗主题、数字、符号和彩色 Emoji"
  xcrun simctl terminate "$device" "$bundle"
  printf '%s\n' "$bundle" > "$out/simulator-bundle-id.txt"
}

build_release() {
  flutter build ios --release --no-codesign --no-pub --target=lib/main.dart
}

package_release() {
  local expected
  if [[ "$1" == quick ]]; then
    # Never rely on a simulator file left behind by an older build.
    expected="${IOS_BUNDLE_ID:-}"
    if [[ -z "$expected" ]]; then
      expected="$(awk '$1 == "AIRSUB_BUNDLE_ID" && $2 == "=" {print $3; exit}' ios/Flutter/App.xcconfig)"
    fi
  else
    expected="$(cat "$out/simulator-bundle-id.txt")"
  fi
  [[ -n "$expected" ]] || { echo "缺少应用标识" >&2; exit 1; }
  python3 tool/ios/apple_build.py package "$PWD/build/ios/iphoneos/Runner.app" \
    "$out/AirSub-iOS-unsigned.ipa" --id "$expected"
  (cd "$out" && shasum -a 256 -c AirSub-iOS-unsigned.ipa.sha256)
}

case "$phase" in
  all)
    prepare_build
    check_flutter
    check_simulator
    build_release
    package_release full
    ;;
  quick)
    prepare_build
    build_release
    package_release quick
    ;;
  prepare) prepare_build ;;
  tests) check_flutter ;;
  checks) prepare_build; check_flutter ;;
  simulator) check_simulator ;;
  release) build_release ;;
  package) package_release full ;;
  package-quick) package_release quick ;;
  *) echo "Unknown iOS build phase" >&2; exit 2 ;;
esac
