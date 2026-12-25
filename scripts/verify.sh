#!/bin/bash
# Reproducible local checks. The app is built but never launched by this script.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh
base="${CLEANUPVIEW_BUILD_DIR:-$HOME/Library/Developer/CleanupView/Build}"
mkdir -p "$base"
export CLEANUPVIEW_CARGO_TARGET="${CLEANUPVIEW_CARGO_TARGET:-$base/Cargo}"
export CARGO_TARGET_DIR="$CLEANUPVIEW_CARGO_TARGET"
cargo test --locked --manifest-path Engine/Cargo.toml
python3 scripts/notices.py --check
for config in Debug Release; do
    xcodebuild -quiet -project CleanupView.xcodeproj -scheme CleanupView -configuration "$config" \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$base/Xcode" build
    app="$base/Xcode/Build/Products/$config/CleanupView.app"
    export CLEANUPVIEW_TEST_ENGINE="$app/Contents/Helpers/cleanup-scan"
    test -s "$app/Contents/Resources/Notices.txt"
    test -x "$CLEANUPVIEW_TEST_ENGINE"
    test -x "$app/Contents/MacOS/CleanupView"
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "0.1.0"
    codesign --verify --deep --strict "$app"
    swift test --scratch-path "$base/Swift" -c "$(echo "$config" | tr '[:upper:]' '[:lower:]')"
done
echo "Verified $app"
