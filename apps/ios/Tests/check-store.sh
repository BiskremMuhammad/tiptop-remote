#!/bin/bash
# What "make testflight" refuses. With small pretend apps, signed by nobody. A package that is right needs our certificate for the store,
# so only the real one shows that. Works in new temporary folders, which the system clears by itself.
set -euo pipefail
check=$(cd "$(dirname "$0")/../Scripts" && pwd)/check-store.sh result=0
# $1: what it says when it refuses. $2: one more change of the Info.plist, as "key=value". $3: one of the rights. $4: what else goes wrong after signing.
refuses() {
    local work app pair; work=$(mktemp -d); app="$work/Payload/Tiptop Remote.app"
    mkdir -p "$app"; cp /usr/bin/true "$app/try"; touch "$app/PrivacyInfo.xcprivacy"
    plutil -create xml1 "$app/Info.plist"; plutil -create xml1 "$work/rights"
    for pair in CFBundleExecutable=try CFBundleIdentifier=com.biskremer.tiptop CFBundleShortVersionString=1.2.3 TiptopServer=https://server.example TiptopGoogleClient=google \
        TiptopAppleSignIn=YES TiptopTestSignIn=NO TiptopPush=YES ${2:+"$2"}; do plutil -replace "${pair%%=*}" -string "${pair#*=}" "$app/Info.plist"; done
    plutil -insert 'com\.apple\.developer\.applesignin' -array "$work/rights"; plutil -insert 'com\.apple\.developer\.applesignin.0' -string Default "$work/rights"
    for pair in application-identifier=28ZZZUC7C5.com.biskremer.tiptop aps-environment=production ${3:+"$3"}; do
        case "$pair" in
            *=true) plutil -replace "${pair%%=*}" -bool true "$work/rights";;
            *) plutil -replace "${pair%%=*}" -string "${pair#*=}" "$work/rights";;
        esac
    done
    codesign -f -s - --entitlements "$work/rights" "$app" 2>/dev/null
    case "${4:-}" in changed) echo changed >>"$app/Info.plist";; second) mkdir "$work/Payload/Other.app";; esac
    ditto -c -k --keepParent "$work/Payload" "$work/app.ipa"
    if ! "$check" "$work/app.ipa" https://server.example 1.2.3 >"$work/out" 2>&1 && grep -qF "$1" "$work/out"; then echo "ok     $1"; else echo "FAILED $1"; cat "$work/out"; result=1; fi
}
refuses "It isn't signed, or was changed afterwards." "" "" changed
refuses "There isn't exactly our app in it." "" "" second
refuses "It has another identifier" CFBundleIdentifier=com.biskremer.tiptop.debug
refuses "It is version 1.2.2, not 1.2.3." CFBundleShortVersionString=1.2.2
refuses "It uses another server." TiptopServer=http://127.0.0.1:8080
refuses "Signing in with Google and Apple isn't both in it." TiptopAppleSignIn=NO
refuses "Anyone could sign in as anyone" TiptopTestSignIn=YES
refuses "(get-task-allow)" "" get-task-allow=true
refuses "It isn't signed for our team." "" application-identifier=AAAAAAAAAA.com.biskremer.tiptop
refuses "what it was signed for don't fit the store." "" aps-environment=development
refuses "what it was signed for don't fit the store." TiptopPush=NO
refuses "what it was signed for don't fit the store." TiptopPush=NO aps-environment=
# Everything else is right here, so it gets as far as the profile, which a copy signed by nobody doesn't have.
refuses "It has no provisioning profile."
steps=$(cd "$(dirname "$check")/../../.." && env -u MAKEFLAGS -u MAKELEVEL make -n testflight SERVER=https://server.example GOOGLE_APPLE=google || true)
# The check above comes too late for this: with another team in the local file, Xcode would already have made a certificate there.
builds=$(sed -e ':a' -e '/\\$/N; s/\\\n//; ta' <<<"$steps" | grep -E 'xcodebuild .* archive$' || true)
if [ -n "$builds" ] && ! grep -qv ' DEVELOPMENT_TEAM=28ZZZUC7C5 ' <<<"$builds"; then echo "ok     The build names our team itself."; else echo "FAILED The build names our team itself."; result=1; fi
# One package for TestFlight and the store. Marked for the team only, it could never go to the store.
if [[ $steps == *app-store-connect* && $steps != *testFlightInternalTestingOnly* ]]; then echo "ok     It can go to the store."; else echo "FAILED It can go to the store."; result=1; fi
exit $result
