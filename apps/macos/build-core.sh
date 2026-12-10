#!/bin/sh
# Build the Rust core for the macOS app and regenerate the Swift bindings.
# Run from anywhere; afterwards `swift build` in apps/macos links the result.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# The "engine" feature compiles the translation engine in. Its C++ sources
# are git submodules (crates/rimu-bergamot/vendor), so get them first:
#   git submodule update --init --filter=blob:none
# The first build takes several minutes; it needs git and cmake.
cargo build --release -p rimu-ffi --features engine

generated="$here/Generated"
rm -rf "$generated"
mkdir -p "$generated"
cargo run --release -p rimu-ffi --features engine --bin uniffi-bindgen -- generate \
    --library "$root/target/release/librimu_ffi.dylib" \
    --language swift \
    --out-dir "$generated"

# Lay the files out as SwiftPM expects: a C module for the scaffolding header
# and the Swift source inside the RimuCore target.
ffi="$here/Sources/rimu_ffiFFI"
mkdir -p "$ffi/include" "$here/Sources/RimuCore"
cp "$generated"/*.h "$ffi/include/"
cp "$generated"/*.modulemap "$ffi/include/module.modulemap"
printf "// SwiftPM needs one source file in a C target; the symbols come from the Rust library.\n" > "$ffi/shim.c"
cp "$generated"/*.swift "$here/Sources/RimuCore/"
rm -rf "$generated"
echo "Core built and bindings generated."
