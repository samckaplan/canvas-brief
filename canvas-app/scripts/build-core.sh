#!/usr/bin/env bash
# Builds the Rust privacy core for iPhone, iPad and Mac and generates its Swift bindings.
#   ios/Frameworks/CanvasCore.xcframework   (iOS device, iOS simulator, macOS universal)
#   ios/CanvasApp/Generated/canvas_core.swift
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
PROFILE="${PROFILE:-release}"
export IPHONEOS_DEPLOYMENT_TARGET=26.0
export MACOSX_DEPLOYMENT_TARGET=26.0
T="$ROOT/target"

rustup target add aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin x86_64-apple-darwin >/dev/null
for target in aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin x86_64-apple-darwin; do
  cargo build -p canvas_core --lib --profile "$PROFILE" --target "$target"
done
cargo build -p canvas_core --lib   # host dylib, read by uniffi-bindgen for metadata
MAC="$T/macos-universal/$PROFILE"
mkdir -p "$MAC"
lipo -create "$T/aarch64-apple-darwin/$PROFILE/libcanvas_core.a" "$T/x86_64-apple-darwin/$PROFILE/libcanvas_core.a" \
  -output "$MAC/libcanvas_core.a"

GEN="$(mktemp -d)"
cargo run -q -p canvas_core --features cli --bin uniffi-bindgen -- generate \
  --library "$T/debug/libcanvas_core.dylib" --language swift --out-dir "$GEN"

HEADERS="$GEN/headers"
mkdir -p "$HEADERS"
cp "$GEN/canvas_coreFFI.h" "$HEADERS/"
cp "$GEN/canvas_coreFFI.modulemap" "$HEADERS/module.modulemap"

OUT="$ROOT/ios/Frameworks/CanvasCore.xcframework"
rm -rf "$OUT"
mkdir -p "$ROOT/ios/Frameworks" "$ROOT/ios/CanvasApp/Generated"
xcodebuild -create-xcframework \
  -library "$T/aarch64-apple-ios/$PROFILE/libcanvas_core.a" -headers "$HEADERS" \
  -library "$T/aarch64-apple-ios-sim/$PROFILE/libcanvas_core.a" -headers "$HEADERS" \
  -library "$MAC/libcanvas_core.a" -headers "$HEADERS" \
  -output "$OUT" >/dev/null
cp "$GEN/canvas_core.swift" "$ROOT/ios/CanvasApp/Generated/canvas_core.swift"
rm -rf "$GEN"
echo "Built $OUT"
