#!/bin/sh
# Build the Rust core for the macOS app and regenerate the Swift bindings.
# Run from anywhere; afterwards `swift build` in apps/macos links the result.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

cargo build --release -p kitte-ffi

generated="$here/Generated"
rm -rf "$generated"
mkdir -p "$generated"
cargo run --release -p kitte-ffi --bin uniffi-bindgen -- generate \
    --library "$root/target/release/libkitte_ffi.dylib" \
    --language swift \
    --out-dir "$generated"

# Lay the files out as SwiftPM expects: a C module for the scaffolding header
# and the Swift source inside the KitteCore target.
ffi="$here/Sources/kitte_ffiFFI"
mkdir -p "$ffi/include" "$here/Sources/KitteCore"
cp "$generated"/*.h "$ffi/include/"
cp "$generated"/*.modulemap "$ffi/include/module.modulemap"
printf "// SwiftPM needs one source file in a C target; the symbols come from the Rust library.\n" > "$ffi/shim.c"
cp "$generated"/*.swift "$here/Sources/KitteCore/"
rm -rf "$generated"
echo "Core built and bindings generated."
