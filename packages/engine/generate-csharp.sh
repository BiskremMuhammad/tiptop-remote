#!/bin/sh
# Writes the C# side of src/bindings.rs, without what only exists on Windows: apps/windows/build.ps1 does that. Never committed.
# Usage: generate-csharp.sh <folder>
set -eu
out=$(mkdir -p "$1" && cd "$1" && pwd)
cd "$(dirname "$0")"
cargo build --package tiptop-engine --lib
target=$(cargo metadata --format-version 1 --no-deps | sed -E 's/.*"target_directory":"([^"]*)".*/\1/')
for library in libtiptop_engine.dylib libtiptop_engine.so tiptop_engine.dll; do
    [ -f "$target/debug/$library" ] && found="$target/debug/$library"
done
# This one goes with the uniffi version in Cargo.toml. It supports nothing newer.
generator=v0.12.1+v0.32.2
tool="$target/tools/$generator/bin/uniffi-bindgen-cs"
[ -x "$tool" ] || cargo install uniffi-bindgen-cs --locked --git https://github.com/NordSecurity/uniffi-bindgen-cs --tag "$generator" --root "$target/tools/$generator"
"$tool" --library "$found" --config uniffi.toml --no-format --out-dir "$out"
