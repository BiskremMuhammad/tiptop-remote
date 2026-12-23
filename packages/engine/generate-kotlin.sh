#!/bin/sh
# Writes the Kotlin side of src/bindings.rs. It is never committed: run this again after every change to the engine.
# Usage: generate-kotlin.sh <folder>
set -eu
out=$(mkdir -p "$1" && cd "$1" && pwd)
cd "$(dirname "$0")"
cargo build --package tiptop-engine --lib
target=$(cargo metadata --format-version 1 --no-deps | sed -E 's/.*"target_directory":"([^"]*)".*/\1/')
for library in libtiptop_engine.dylib libtiptop_engine.so tiptop_engine.dll; do
    [ -f "$target/debug/$library" ] && found="$target/debug/$library"
done
cargo run --quiet --package tiptop-engine --features bindgen --bin uniffi-bindgen -- generate --language kotlin --no-format --out-dir "$out" "$found"
