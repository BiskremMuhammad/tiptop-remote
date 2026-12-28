#!/bin/bash
# For "make android-sign-bundle": checks the bundle for Google Play, signs it with the owner's key and checks the signature. Uploads nothing.
# $1: the key. $2: the unsigned bundle. $3: where the signed one goes. $4: the SHA-256 of the only key that is ours.
# Google wants Java's own tool for a bundle. It asks for the password itself. It is never an argument, which other programs could see, and never written down.
set -euo pipefail
key=$1 from=$2 to=$3 ours=$(tr a-f A-F <<<"$4")
# It gets its real name only when everything is right. Else nothing with our signature stays behind.
unchecked=${to%.aab}-unchecked.aab
trap 'rm -f "$unchecked"' EXIT
stop() { echo "$1" >&2; exit 1; }
[ -f "$from" ] || stop "There is no bundle to sign yet. First: make android-release"
[ -f "$key" ] || stop "Say where the key is: make android-sign-bundle KEY=<file>"

[ -x "${JAVA_HOME:-}/bin/jarsigner" ] || export JAVA_HOME=/opt/homebrew/opt/openjdk@17
# Its answers are read below, so they have to be in English.
english=(-J-Duser.language=en -J-Duser.country=US)

# The last one goes first, so that it can't be taken for the new one.
rm -f "$to" "$unchecked"

# Before the key is used. In a bundle the manifest is a protocol buffer: a name, its length and its value after it.
says() { unzip -p "$from" base/manifest/AndroidManifest.xml | NAME=$1 perl -0777 -ne 'my $n = $ENV{NAME}; print substr($_, $+[0], ord $1) if /\x12\Q${\chr length $n}$n\E\x1a([\x01-\x7f])/s'; }
[ "$(says package)" = com.biskremer.tiptop ] || stop "This isn't Tiptop."
[ "$(says debuggable)" != true ] || stop "This is a debug build: over a cable its data could be read."
build=$(says versionCode)
[ "${build:-0}" -gt 1 ] || stop "It has no build number of its own."

"$JAVA_HOME/bin/jarsigner" "${english[@]}" -keystore "$key" -storetype PKCS12 -sigalg SHA256withRSA -digestalg SHA-256 -signedjar "$unchecked" "$from" tiptop || stop "It wasn't signed."
# It also ends well when nothing is signed, or only a part.
said=$("$JAVA_HOME/bin/jarsigner" "${english[@]}" -verify "$unchecked") || stop "The signature isn't good."
grep -q '^jar verified\.' <<<"$said" || stop "It isn't signed."
! grep -q 'unsigned entries' <<<"$said" || stop "Something in it isn't signed."
signers=$("$JAVA_HOME/bin/keytool" "${english[@]}" -printcert -jarfile "$unchecked") || stop "The signature can't be read."
[ "$(grep -c '^Signer #' <<<"$signers")" = 1 ] || stop "It has more than one signature."
found=$(sed -nE 's/^[[:space:]]*SHA256: ([0-9A-F:]+)$/\1/p' <<<"$signers")
[ "$found" = "$ours" ] || stop "This isn't our key, so there is no bundle for Google Play. Its SHA-256: ${found:-none}"
mv "$unchecked" "$to"
echo "Signed with our key: $to"
echo "Version $(says versionName), build $build"
