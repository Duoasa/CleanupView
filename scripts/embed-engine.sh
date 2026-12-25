#!/bin/bash
set -euo pipefail
cd "$SRCROOT"
source scripts/toolchain.sh
export CARGO_TARGET_DIR="${CLEANUPVIEW_CARGO_TARGET:-$PROJECT_TEMP_DIR/Cargo}"
mkdir -p "$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
helper="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers/cleanup-scan"
slices=()
for arch in $ARCHS; do
    case "$arch" in
        arm64) target=aarch64-apple-darwin ;;
        x86_64) target=x86_64-apple-darwin ;;
        *) echo "Unsupported target $arch" >&2; exit 1 ;;
    esac
    cargo build --manifest-path Engine/Cargo.toml --locked --target "$target" --release
    slices+=("$CARGO_TARGET_DIR/$target/release/cleanup-scan")
done
if [[ ${#slices[@]} = 1 ]]; then
    install -m 755 "${slices[0]}" "$helper"
else
    xcrun lipo -create "${slices[@]}" -output "$helper"
fi
/usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$helper"
