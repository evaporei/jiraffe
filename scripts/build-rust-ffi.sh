#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

PROFILE="release"
CARGO_FLAGS=("--release")

for arg in "$@"; do
    case "$arg" in
        --debug)
            PROFILE="debug"
            CARGO_FLAGS=()
            ;;
        --release)
            PROFILE="release"
            CARGO_FLAGS=("--release")
            ;;
        *)
            echo "Usage: $0 [--debug|--release]" >&2
            exit 1
            ;;
    esac
done

export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

echo "Building jiraffe-ffi ($PROFILE, macOS >= $MACOSX_DEPLOYMENT_TARGET)..."
if [[ "$PROFILE" == "release" ]]; then
    cargo build -p jiraffe-ffi --lib --release
else
    cargo build -p jiraffe-ffi --lib
fi

DYLIB_PATH="$ROOT_DIR/target/$PROFILE/libjiraffe_ffi.dylib"
STATICLIB_PATH="$ROOT_DIR/target/$PROFILE/libjiraffe_ffi.a"

if [[ ! -f "$DYLIB_PATH" || ! -f "$STATICLIB_PATH" ]]; then
    echo "Expected Rust libraries not found at $DYLIB_PATH / $STATICLIB_PATH" >&2
    exit 1
fi

TMP_OUT="$(mktemp -d "${TMPDIR:-/tmp}/jiraffe-uniffi.XXXXXX")"
trap 'rm -rf "$TMP_OUT"' EXIT

echo "Generating Swift UniFFI bindings..."
cargo run -p jiraffe-ffi --bin uniffi-bindgen -- \
    generate \
    --library "$DYLIB_PATH" \
    --language swift \
    --out-dir "$TMP_OUT"

INCLUDE_DIR="$ROOT_DIR/Sources/CJiraffeFFI/include"
LIB_DIR="$ROOT_DIR/Sources/CJiraffeFFI/lib"
SWIFT_GEN_DIR="$ROOT_DIR/Sources/JiraffeFFI/Generated"

mkdir -p "$INCLUDE_DIR" "$LIB_DIR" "$SWIFT_GEN_DIR"

# Install generated C headers
rm -f "$INCLUDE_DIR"/*.h "$INCLUDE_DIR"/module.modulemap
cp "$TMP_OUT"/*FFI.h "$INCLUDE_DIR/"

# Merge all generated UniFFI modulemaps into a single SwiftPM-compatible module.modulemap
{
    for mm in "$TMP_OUT"/*FFI.modulemap; do
        cat "$mm"
        echo ""
    done
} > "$INCLUDE_DIR/module.modulemap"

# Install generated Swift bindings
rm -f "$SWIFT_GEN_DIR"/*.swift
cp "$TMP_OUT"/*.swift "$SWIFT_GEN_DIR/"

# Install static library atomically so SwiftPM detects updates reliably
cp "$STATICLIB_PATH" "$LIB_DIR/libjiraffe_ffi.a.tmp"
mv -f "$LIB_DIR/libjiraffe_ffi.a.tmp" "$LIB_DIR/libjiraffe_ffi.a"

echo "Generated FFI artifacts:"
echo "  Headers:   $INCLUDE_DIR"
echo "  Bindings:  $SWIFT_GEN_DIR"
echo "  Staticlib: $LIB_DIR/libjiraffe_ffi.a"
