#!/bin/sh
# make test-closing: closing the window closes the open computer. $1: Sparkle. $2: a folder to build in.
set -eu
framework=$(dirname "$(find "$1" -type d -name Sparkle.framework -path '*macos*' | head -1)") work=$2 top=$(cd "$(dirname "$0")/../../.." && pwd)
rm -rf "$work" && mkdir -p "$work" && cp "$top/apps/mac/Tests/closing.swift" "$work/main.swift"
target=$(uname -m)-apple-macos14
swiftc -swift-version 6 -D DEBUG -suppress-warnings -target "$target" -parse-as-library -emit-module -emit-module-path "$work/RemoteKit.swiftmodule" -emit-library -static -module-name RemoteKit -o "$work/libRemoteKit.a" \
    $(find "$top/packages/RemoteKit/Sources/RemoteKit" -name '*.swift')
swiftc -swift-version 5 -D DEBUG -suppress-warnings -target "$target" -I "$work" -L "$work" -lRemoteKit -F "$framework" -framework Sparkle -Xlinker -rpath -Xlinker "$framework" -o "$work/closing" \
    "$top"/apps/apple/*.swift $(ls "$top"/apps/mac/Sources/*.swift | grep -v '/TiptopApp.swift$') "$work/main.swift"
# With the PIN, so that nothing opens before the test answers.
TIPTOP_DEMO=pin "$work/closing"
