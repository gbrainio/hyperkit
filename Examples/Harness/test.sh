#!/bin/sh
# Runs the harness's UI tests: an iPhone simulator, this Mac, or both.
#   ./test.sh [ios|mac|both]
# The Mac tests drive the real pointer and keyboard: leave the Mac alone
# while they run, with its display awake and unlocked.
set -eu
cd "$(dirname "$0")"
which xcodegen >/dev/null || { echo "xcodegen is needed: brew install xcodegen"; exit 1; }
xcodegen generate --quiet
what="${1:-both}"
device="${HARNESS_DEVICE:-iPhone 17 Pro}"
dd="${HARNESS_DERIVED_DATA:-build}"
if [ "$what" = ios ] || [ "$what" = both ]; then
  xcodebuild test -project Harness.xcodeproj -scheme HarnessiOS -derivedDataPath "$dd" \
    -destination "platform=iOS Simulator,name=$device" -quiet
fi
if [ "$what" = mac ] || [ "$what" = both ]; then
  xcodebuild test -project Harness.xcodeproj -scheme HarnessMac -derivedDataPath "$dd" \
    -destination "platform=macOS" -quiet
fi
