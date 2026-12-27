#!/bin/sh
# make test-keychain: tries keeping keys and lists with the real keychain, before the app does it with real ones.
# $1: the finished app, whose signature and profile are borrowed. $2: a folder to build in.
set -eu
app=$1; work=$2; kit=$(dirname "$0")/../../../packages/RemoteKit/Sources/RemoteKit
bundle="$work/Rehearsal.app/Contents"; me="$bundle/MacOS/rehearsal"
mkdir -p "$bundle/MacOS"
cp "$(dirname "$0")/keychain.swift" "$work/main.swift"
swiftc -swift-version 6 "$work/main.swift" "$kit/../../Tests/RemoteKitTests/FreshKeysOnly.swift" "$kit"/*.swift -o "$work/other"
cp "$work/other" "$me"
cp "$app/Contents/embedded.provisionprofile" "$bundle/"
plutil -create xml1 "$bundle/Info.plist"
plutil -insert CFBundleIdentifier -string com.biskremer.tiptop "$bundle/Info.plist"
plutil -insert CFBundleExecutable -string rehearsal "$bundle/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$bundle/Info.plist"
codesign -d --entitlements - --xml "$app" >"$work/rights.plist" 2>/dev/null
(cd "$work" && codesign -d --extract-certificates=certificate "$app" 2>/dev/null)
signer=$(shasum "$work/certificate0" | cut -d ' ' -f 1)
group=$(plutil -extract keychain-access-groups.0 raw -o - "$work/rights.plist")
codesign -f -o runtime -s "$signer" --entitlements "$work/rights.plist" "$work/Rehearsal.app" 2>/dev/null

result=0
files=$(mktemp -d)
"$me" app "$files" || { echo "FAILED (exit $?). 137 means that macOS didn't let it start: the profile doesn't fit."; result=1; }
"$work/other" other "$group" || result=1
# One that claims the app's place, without the profile. macOS has to kill it at once, which is exit 137.
cp "$work/other" "$work/claims"
codesign -f -s - --entitlements "$work/rights.plist" "$work/claims" 2>/dev/null
claimed=0; "$work/claims" other "$group" >/dev/null 2>&1 || claimed=$?
if [ $claimed = 137 ]; then echo "ok     a program that claims the app's place isn't started"; else echo "FAILED a program that claims the app's place was started (exit $claimed)"; result=1; fi
"$me" clean "$files" || result=1
exit $result
