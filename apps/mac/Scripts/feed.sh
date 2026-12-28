#!/bin/bash
# For "make feed", and for "make test-updates": signs a release and the list that brings it to every Mac. Uploads nothing.
# $1: the zip. $2: the app from it. $3: a new folder for both. $4: where the list is online. $5: where the zip will be, with VERSION and BUILD. $6: Sparkle.
# $7: the git repository whose tags name the releases there were.
# Reads the update key from its input, or asks for it. It is never written down and never an argument, which other programs could see.
set -euo pipefail
zip=$1 info=$2/Contents/Info.plist out=$3 list=$4 downloads=$5 sparkle=$6 here=$(cd "$(dirname "$0")" && pwd)
stop() { echo "$1" >&2; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw "$info") build=$(plutil -extract CFBundleVersion raw "$info")
code=$(curl -s -m 30 -o "$out/live.xml" -w '%{http_code}' "$list") || true
case "$code" in
    200) live=$(sed -nE 's/.*<sparkle:version>([0-9]+)<.*/\1/p' "$out/live.xml" | sort -n | tail -1)
        [ -n "$live" ] && [ "$build" -gt "$live" ] || stop "Build $build isn't newer than what people have (${live:-unknown}).";;
    404) echo "There is no list online yet. This is the first.";;
    *) stop "Our website doesn't say which version people have.";;
esac
rm -f "$out/live.xml"
# The list may have been taken back, and then only the tags know.
tags=$(git ls-remote --tags "$7" 'refs/tags/mac/v*') || stop "GitHub doesn't say which releases there were."
last=$(sed -nE 's/.*\+([0-9]+)(\^\{\})?$/\1/p' <<<"$tags" | sort -n | tail -1)
[ -z "$last" ] || [ "$build" -gt "$last" ] || stop "Build $build isn't newer than the last release ($last)."

if [ -t 0 ]; then
    echo "Close any computer that is open in Tiptop before you copy the key, because the clipboard goes along."
    read -rsp "Paste the Tiptop update key from the password manager, then press Return. It isn't shown. " key; echo
    [ "$(pbpaste)" != "$key" ] || pbcopy </dev/null
else read -r key || [ -n "$key" ]; fi
public=$(printf '%s\n' "$key" | swift "$here/update-key.swift" public)
[ "$(plutil -extract SUPublicEDKey raw "$info")" = "$public" ] && [ "$(plutil -extract SUFeedURL raw "$info")" = "$list" ] || stop "This release wasn't made for updates, or with another key."
downloads=${downloads//VERSION/$version} downloads=${downloads//BUILD/$build}
cp "$zip" "$out/Tiptop-Remote-$version-$build.zip"
printf '%s\n' "$key" | "$sparkle/bin/generate_appcast" --ed-key-file - --download-url-prefix "$downloads/" -o "$out/mac.xml" "$out"
grep -q "<sparkle:version>$build<" "$out/mac.xml"
printf '%s\n' "$key" | "$sparkle/bin/sign_update" --ed-key-file - --verify "$out/mac.xml"
echo "Ready in $out, for the tag mac/v$version+$build. First the zip to GitHub, then mac.xml to our website: VERSIONING.md."
