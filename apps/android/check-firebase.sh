#!/bin/bash
# For "make android-values": whether the four values for notifications can be right. It names the line that is wrong and never shows a value.
# They come in the environment, where a quote or a space in one of them does no harm.
set -euo pipefail
export LC_ALL=C
bad=0
line() { [[ ${!1:-} =~ ^$2$ ]] || { bad=1; if [ -z "${!1:-}" ]; then echo "$1 is missing in google.local.mk." >&2; else echo "$1 in google.local.mk is wrong. It should be $3, without spaces or quotes." >&2; fi; }; }
line FIREBASE_APP '1:[0-9]+:android:[0-9a-f]+' "the App ID: 1, the number, android and a code, with a colon between them"
line FIREBASE_NUMBER '[0-9]+' "the project number, only digits"
line FIREBASE_PROJECT '[a-z][a-z0-9-]{4,28}[a-z0-9]' "the project ID, not its name: small letters, digits and -"
line FIREBASE_KEY 'AIza[0-9A-Za-z_-]{35}' "the API key: AIza and 35 more characters"
[ $bad = 0 ] || exit 1
number=${FIREBASE_APP#1:}
[ "${number%%:*}" = "$FIREBASE_NUMBER" ] || { echo "FIREBASE_APP and FIREBASE_NUMBER in google.local.mk are from two different projects." >&2; exit 1; }
echo "The four values for notifications are there and have the right shape."
