#!/bin/bash
# Release-only, opt-in startup disk measurement. Building never scans a disk.
set -euo pipefail
cd "$(dirname "$0")/.."
base="${CLEANUPVIEW_BUILD_DIR:-$HOME/Library/Developer/CleanupView/Build}/StartupBenchmark"
app="$base/StartupBenchmark.app/Contents"
host="$app/MacOS/StartupBenchmark"
usage() {
    cat <<'HELP'
Build only: bash scripts/startup-benchmark.sh --build
Run once:   bash scripts/startup-benchmark.sh --run --cache-root /absolute/private/test-directory [--force-full]

--run scans the actual startup disk, read-only. Each invocation starts a new
process. Supply a fresh directory for the first run, reuse it for subsequent
runs and use --force-full to bypass the previous snapshot. The private test
index is retained in CleanupView-Benchmark under that directory. The host
writes one JSON record with aggregate metrics only. No arguments only show help.
HELP
}

case "${1:-}" in
    ""|-h|--help) usage; exit 0 ;;
    --build) [[ $# == 1 ]] || { usage >&2; exit 64; } ;;
    --run)
        [[ ( $# == 3 || ( $# == 4 && $4 == --force-full ) ) && $2 == --cache-root && $3 == /* ]] ||
            { usage >&2; exit 64; }
        [[ -x "$host" && -x "$app/Helpers/cleanup-scan" ]] ||
            { echo "Build the benchmark with --build first." >&2; exit 66; }
        # Only the host's JSON belongs in the measurement log.
        exec "$host" "$@" 2>/dev/null
        ;;
    *) usage >&2; exit 64 ;;
esac

source scripts/toolchain.sh
mkdir -p "$app"/{MacOS,Helpers}
export CARGO_TARGET_DIR="$base/Cargo"
cargo build --locked --release --manifest-path Engine/Cargo.toml
cp "$CARGO_TARGET_DIR/release/cleanup-scan" "$app/Helpers/"
swift build -c release --scratch-path "$base/Swift" -Xswiftc -enable-testing
lib="$(swift build -c release --scratch-path "$base/Swift" --show-bin-path)"

# Only the private build substitutes the scanner initializer and optional
# force-full flag. Refuse to compile if the live call site changed.
sed '/^@main$/d' App/CleanupViewApp.swift > "$base/PreviewHost.swift"
sed -e 's/ScanEngine()\.scan(/StartupBenchmark.engine.scan(/' \
    -e 's/forceFull: forceFull) {/forceFull: forceFull || StartupBenchmark.forceFull) {/' \
    App/ReviewModel.swift > "$base/ReviewModel.swift"
if [[ "$(grep -c 'StartupBenchmark.engine.scan(.*StartupBenchmark.forceFull)' "$base/ReviewModel.swift")" != 1 ]] ||
        grep -q 'ScanEngine()' "$base/ReviewModel.swift"; then
    echo "Cannot isolate the benchmark cache with the current scan entry point." >&2
    exit 1
fi
sources=("$base/PreviewHost.swift" "$base/ReviewModel.swift")
for file in App/*.swift; do
    case "$file" in App/CleanupViewApp.swift|App/ReviewModel.swift) continue ;; esac
    sources+=("$file")
done
swiftc -swift-version 6 -O -whole-module-optimization -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" -I "$lib" -I "$lib/Modules" -L "$lib" -lCleanupKit \
    "${sources[@]}" Tests/Smoke/StartupBenchmark.swift -o "$host"
echo "Release benchmark built. No scan was started."
