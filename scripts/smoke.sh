#!/bin/bash
# Isolated preview host. No system Trash, service restarts or uninstall requests.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh
base="${CLEANUPVIEW_BUILD_DIR:-$HOME/Library/Developer/CleanupView/Build}"
mkdir -p "$base"
case "${1:-}" in
    "") config=debug; optimization=-Onone; host=Smoke ;;
    --stress) config=release; optimization=-O; host=Load ;;
    --sample) config=debug; optimization=-Onone; host=Sample ;;
    *) echo "usage: $0 [--stress|--sample]" >&2; exit 2 ;;
esac
out="$(mktemp -d "/private/tmp/CleanupView-Smoke-XXXXXXXX")"
out="$(cd "$out" && pwd -P)"
bundleName=Smoke
if [[ $host == Sample ]]; then bundleName=CleanupViewSample; fi
app="$out/$bundleName.app/Contents"
mkdir -p "$app"/{MacOS,Helpers}
if [[ $host == Smoke ]]; then
    mkdir -p "$out/Sample"/{Library/Caches/Example,Downloads,Library/Logs,Documents,.codex/cache}
    for name in "Library/Caches/Example/image.cache" "Downloads/Utility.dmg" "Library/Logs/Example.log" ".codex/cache/gpu.bin" "Documents/Notes.txt"; do
        dd if=/dev/zero of="$out/Sample/$name" bs=4096 count=12 2>/dev/null
        touch -t 202001011200 "$out/Sample/$name"
    done
    dd if=/dev/zero of="$out/Sample/Downloads/Notes.pdf" bs=1024 count=98 2>/dev/null
    dd if=/dev/zero of="$out/Sample/Documents/Data.csv" bs=1024 count=940 2>/dev/null
    bundle="$out/Sample/Applications/Sample.app/Contents"
    mkdir -p "$bundle/MacOS"
    plutil -create binary1 "$bundle/Info.plist"
    plutil -insert CFBundleIdentifier -string org.example.sample "$bundle/Info.plist"
    plutil -insert CFBundlePackageType -string APPL "$bundle/Info.plist"
    plutil -insert CFBundleExecutable -string Sample "$bundle/Info.plist"
    plutil -insert CFBundleShortVersionString -string 1.0 "$bundle/Info.plist"
    touch "$bundle/MacOS/Sample"
    chmod 700 "$bundle/MacOS/Sample"
fi
swift build -c "$config" --scratch-path "$base/Swift"
lib="$(swift build -c "$config" --scratch-path "$base/Swift" --show-bin-path)"
cargo build --locked --release --manifest-path Engine/Cargo.toml
cp "${CARGO_TARGET_DIR:-Engine/target}/release/cleanup-scan" "$app/Helpers/"
sed '/^@main$/d' App/CleanupViewApp.swift >"$out/PreviewHost.swift"
sources=()
if [[ $host == Sample ]]; then sources+=("-DCLEANUPVIEW_SAMPLE"); fi
for name in App/*.swift; do
    if [[ "$name" != "App/CleanupViewApp.swift" ]]; then sources+=("$name"); fi
done
swiftc -swift-version 6 "$optimization" -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
    -I "$lib" -I "$lib/Modules" -L "$lib" -lCleanupKit \
    "$out/PreviewHost.swift" "${sources[@]}" "Tests/Smoke/$host.swift" -o "$app/MacOS/$bundleName"
echo "Preview: $out"
if [[ $host == Sample ]]; then
    plutil -create xml1 "$app/Info.plist"
    plutil -insert CFBundleIdentifier -string org.cleanupview.SmartSample "$app/Info.plist"
    plutil -insert CFBundlePackageType -string APPL "$app/Info.plist"
    plutil -insert CFBundleName -string "CleanupView 样本版" "$app/Info.plist"
    plutil -insert CFBundleExecutable -string "$bundleName" "$app/Info.plist"
    plutil -insert NSPrincipalClass -string NSApplication "$app/Info.plist"
    codesign --force --sign - --timestamp=none "$app/Helpers/cleanup-scan"
    codesign --sign - --timestamp=none "$out/$bundleName.app"
    codesign --verify --deep --strict "$out/$bundleName.app"
    echo "Sample: $out/$bundleName.app"
elif [[ $host == Load ]]; then
    python3 scripts/benchmark.py --worker "$app/Helpers/cleanup-scan" --ui "$app/MacOS/Smoke"
else
    "$app/MacOS/Smoke" "$out"
fi
