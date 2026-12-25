#!/bin/bash
# Use the developer's toolchain, or an isolated install for local builds.
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if [[ -n "${CLEANUPVIEW_RUST_HOME:-}" ]] || ! command -v cargo >/dev/null; then
    export PATH="${CLEANUPVIEW_RUST_HOME:-$HOME/Library/Developer/CleanupView/CV010/Toolchain}/bin:$PATH"
    export DYLD_FALLBACK_LIBRARY_PATH="${CLEANUPVIEW_RUST_HOME:-$HOME/Library/Developer/CleanupView/CV010/Toolchain}/lib:${DYLD_FALLBACK_LIBRARY_PATH:-/usr/local/lib:/usr/lib}"
fi
if ! command -v cargo >/dev/null; then
    echo "Install stable Rust with cargo, or set CLEANUPVIEW_RUST_HOME." >&2
    exit 1
fi
export MACOSX_DEPLOYMENT_TARGET=14.0
