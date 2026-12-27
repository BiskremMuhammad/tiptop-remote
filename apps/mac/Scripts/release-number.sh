#!/bin/bash
# For "make release": where a release may come from, and its build number. The updater goes by that number, so a wrong one can't be put right:
# a Mac never takes a lower one, nor another app with the same.
# source <branch>: only that branch exactly as it is at GitHub, so that everyone can see what they got. Shows the number.
# made <app> <number>: the finished app really has it, because Xcode takes settings from more places than one.
set -euo pipefail
config=$(cd "$(dirname "$0")/../Config" && pwd)
stop() { echo "$1" >&2; exit 1; }
key=$(sed -nE 's/^TIPTOP_UPDATE_KEY = *(.*[^ ]) *$/\1/p' "$config/App.xcconfig")

case "$1" in
source)
    case "$2" in main|release/?*) ;; *) stop "A release is made only from main or from a branch named release/….";; esac
    [ -z "$(git status --porcelain)" ] || stop "There are changes that aren't committed. A release is made only from $2 as it is at GitHub."
    { git fetch -q origin "refs/heads/$2" && [ "$(git rev-parse HEAD)" = "$(git rev-parse FETCH_HEAD)" ]; } || stop "This isn't $2 as it is at GitHub. A release is made only from that."
    [ "$(git rev-parse --is-shallow-repository)" = false ] || stop "The build number counts every commit, and this copy doesn't have them all."
    # Xcode puts that file above everything else, also above the number from here.
    if [ -n "$key" ]; then [ -z "${XCODE_XCCONFIG_FILE:-}" ] || stop "XCODE_XCCONFIG_FILE is set. A release that updates itself takes its build number only from the commits, so take that away."
    else echo "This copy will never update itself, because there is no update key yet: make update-key. Don't give it to anybody else." >&2; fi
    git rev-list --count HEAD;;
made)
    inside=$(plutil -extract SUPublicEDKey raw "$2/Contents/Info.plist" 2>/dev/null) || inside=
    [ "$inside" = "$key" ] || stop "The update key in this copy isn't the one in App.xcconfig."
    [ -z "$key" ] || [ "$(plutil -extract CFBundleVersion raw "$2/Contents/Info.plist")" = "$3" ] || stop "This copy has another build number than $3, so it can't be a release that updates itself.";;
*) stop "source or made?";;
esac
