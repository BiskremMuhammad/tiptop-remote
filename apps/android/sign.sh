#!/bin/bash
# For "make android-sign": signs the release copy with the owner's key and checks what came out. Uploads and installs nothing.
# $1: the key. $2: the unsigned copy. $3: where the signed one goes. $4: the SHA-256 of the only key that is ours.
# Android's own tool asks for the password. It is never an argument, which other programs could see, and never written down.
set -euo pipefail
key=$1 from=$2 to=$3 ours=$(tr -d ': ' <<<"$4" | tr A-F a-f)
# It gets its real name only when everything is right.
unchecked=${to%.apk}-unchecked.apk
stop() { echo "$1" >&2; exit 1; }
[ -f "$from" ] || stop "There is no copy to sign yet. First: make android-release"
[ -f "$key" ] || stop "Say where the key is: make android-sign KEY=<file>"

[ -x "${JAVA_HOME:-}/bin/java" ] || export JAVA_HOME=/opt/homebrew/opt/openjdk@17
sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk}/build-tools
tools=$sdk/$(ls "$sdk" | grep -E '^[0-9.]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)

"$tools/apksigner" sign --ks "$key" --v4-signing-enabled false --in "$from" --out "$unchecked" || stop "It wasn't signed."
signers=$("$tools/apksigner" verify --print-certs "$unchecked") || stop "The signature isn't good."
found=$(sed -nE 's/^.*certificate SHA-256 digest: ([0-9a-f]{64})$/\1/p' <<<"$signers" | sort -u)
[ "$found" = "$ours" ] || stop "This isn't our key, so there is no copy for people. Its SHA-256: ${found:-none}"
about=$("$tools/aapt2" dump badging "$unchecked") || stop "The copy can't be read."
grep -q "^package: name='com.biskremer.tiptop' " <<<"$about" || stop "This isn't Tiptop."
! grep -q '^application-debuggable' <<<"$about" || stop "This is a debug build: over a cable its data could be read."
mv "$unchecked" "$to"
echo "Signed with our key: $to"
sed -nE "s/^package: .*versionCode='([^']*)' versionName='([^']*)'.*/Version \2, build \1/p" <<<"$about"
