#!/bin/bash
# What the finished apps know, and everybody can read in them: the server and Google's client ids.
# They are variables of the repository and come in the environment. A variable changes without a pull request, so values.sha256 holds one SHA-256 over all of them.
#   values.sh check                          right before a build uses them: each has its shape, and together they are the ones that were approved
#   values.sh sum                            that SHA-256, for values.sha256
#   values.sh check firebase, sum firebase   the same for Android's four for notifications, with firebase.sha256. check-firebase.sh knows their shapes
#   values.sh inside "NAME NAME" <file> …    whether a finished program holds exactly these. Reads .aab too
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
id='[0-9]+-[0-9a-z]+\.apps\.googleusercontent\.com' host='[a-z0-9-]+(\.[a-z0-9-]+)+'
lines() {
    local name shape
    while read -r name shape; do
        # Names the line that is wrong, never the value.
        [[ ${!name:-} =~ ^$shape$ ]] && [ ${#BASH_REMATCH[0]} -lt 128 ] || { echo "$name is missing or doesn't look right." >&2; return 1; }
        printf '%s=%s\n' "$name" "${!name}"
    done <<END
SERVER https://$host
GOOGLE_APPLE $id
GOOGLE_WEB $id
GOOGLE_DESKTOP $id
END
}
firebase() { local name; for name in FIREBASE_APP FIREBASE_KEY FIREBASE_PROJECT FIREBASE_NUMBER; do [ -n "${!name:-}" ] || { echo "$name is missing." >&2; return 1; }; printf '%s=%s\n' "$name" "${!name}"; done; }
case "${2:-}" in firebase) which=firebase approved=firebase.sha256;; *) which=lines approved=values.sha256;; esac
sum() { local all; all=$($which) || return 1; printf '%s\n' "$all" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d ' ' -f 1; }
case "${1:-}" in
    sum) sum;;
    check)
        is=$(sum) || exit 1
        [ -f "$here/$approved" ] && [ "$is" = "$(tr -d '\r\n' <"$here/$approved")" ] || { echo "The variables aren't the ones that were approved: another sum than in $approved." >&2; exit 1; }
        echo "The values are the approved ones.";;
    inside)
        python=$(command -v python3 || command -v python)
        "$python" -I - "${@:2}" <<'END'
import os, sys, zipfile
data = b""
for path in sys.argv[2:]:
    if path.endswith(".aab"):
        with zipfile.ZipFile(path) as z: data += b"".join(z.read(name) for name in z.namelist() if name.endswith(".dex"))
    else: data += open(path, "rb").read()
for name in sys.argv[1].split():
    # Android and .NET write the length in front. So a longer or a shorter address doesn't count.
    value = os.environ[name].encode()
    if not 0 < len(value) < 128 or bytes([len(value)]) + value not in data: sys.exit(f"{name} isn't in the finished app.")
print("The finished app holds the approved values.")
END
        ;;
    *) sed -n '2,8p' "$0"; exit 2;;
esac
