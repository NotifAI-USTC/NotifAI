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
    test -x build/ios/iphonesimulator/Runner.app/Runner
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
