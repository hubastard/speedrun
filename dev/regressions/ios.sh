#!/usr/bin/env bash
# The iOS regression checks (issues #30 and #31): builds RegressTest for the simulator, installs
# it on DEVICE (a booted simulator's UDID, default: booted) and runs dev/regressions/ios/*.yaml.
# Needs Xcode. From the repository's root:
#   DEVICE=<udid> dev/regressions/ios.sh [path/to/speedrun] [speedrun test's options...]
set -euo pipefail
SR=${1:-./speedrun}
shift || true
DEVICE=${DEVICE:-booted}
OUT="$(mktemp -d -t regresstest.XXXXXX)"
trap 'rm -rf "$OUT"' EXIT
APP="$OUT/RegressTest.app"
mkdir -p "$APP"
cp dev/regressions/ios/RegressTest/Info.plist "$APP/"
xcrun -sdk iphonesimulator swiftc -parse-as-library -target arm64-apple-ios17.0-simulator -O \
  -o "$APP/RegressTest" dev/regressions/ios/RegressTest/main.swift
codesign -s - --force "$APP" > /dev/null 2>&1
xcrun simctl install "$DEVICE" "$APP"
# Issue #31 is about iOS 27: on an older runtime photos.yaml passes before the fix too.
xcrun simctl list devices | grep -F "$( [ "$DEVICE" = booted ] && echo Booted || echo "$DEVICE")" || true
xcrun simctl list runtimes | grep -i ios || true
if [ "$DEVICE" = booted ]; then
  "$SR" test "$@" dev/regressions/ios
else
  "$SR" test --device "$DEVICE" "$@" dev/regressions/ios
fi
