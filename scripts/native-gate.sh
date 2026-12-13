#!/usr/bin/env bash
# Run from a clean checkout with the matching SDK. No signing or publication.
set -euo pipefail
cd "$(dirname "$0")/../mobile"
flags=(--no-pub --dart-define=VITE_API_BASE_URL=https://api.notifai.invalid/api --dart-define=WEB_BASE_URL=https://notifai.invalid)
case "$1" in
  android-release)
    flutter pub get
    flutter build apk --release --target-platform android-arm64 "${flags[@]}"
    apk=$(find build/app/outputs -name '*release*.apk' -print -quit)
    test -s "$apk"
    unzip -tq "$apk"
    ;;
  ios-simulator)
    xcodebuild -version
    flutter pub get
    flutter build ios --debug --simulator --no-codesign "${flags[@]}"
    app=build/ios/iphonesimulator/Runner.app
    test -x "$app/Runner"
    for extension in DeadlineWidget NoticeShare; do
      test -x "$app/PlugIns/$extension.appex/$extension"
    done
    bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
    # Never boot, erase or take screenshots of an existing personal simulator.
    device=$(xcrun simctl create "NotifAI smoke $$" 'iPhone 16')
    trap 'xcrun simctl shutdown "$device" || true; xcrun simctl delete "$device"' EXIT
    xcrun simctl bootstatus "$device" -b
    xcrun simctl install "$device" "$app"
    mkdir -p build/simulator-evidence
    for launch in cold restart; do
      if [[ $launch == restart ]]; then
        xcrun simctl ui "$device" content_size accessibility-medium
      fi
      xcrun simctl launch "$device" "$bundle"
      if [[ $launch == restart ]]; then
        xcrun simctl openurl "$device" 'notifai://detail/ios-smoke'
      fi
      # simctl launch returns before Flutter paints; termination below also
      # fails the job if the process exited during the settle window.
      sleep 5
      xcrun simctl io "$device" screenshot "build/simulator-evidence/$launch.png"
      xcrun simctl terminate "$device" "$bundle"
    done
    ;;
  ohos)
    command -v devecocli
    flutter build hap --help >/dev/null
    flutter pub get
    flutter build hap --debug --no-codesign "${flags[@]}"
    cd ohos
    devecocli build --modules entry --build-mode debug
    hap=$(find entry/build -name '*.hap' -print -quit)
    test -s "$hap"
    unzip -tq "$hap"
    ;;
  *) echo 'Expected android-release, ios-simulator or ohos' >&2; exit 2 ;;
esac
