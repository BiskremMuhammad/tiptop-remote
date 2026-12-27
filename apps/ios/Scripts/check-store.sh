#!/bin/bash
# For "make testflight": looks at the finished package for App Store Connect, because one that is made wrongly looks the same until somebody has it.
# $1: the .ipa. $2: the server it must use. $3: the version. Changes nothing and sends nothing.
set -euo pipefail
stop() { echo "$1" >&2; exit 1; }
open=$(mktemp -d)
trap 'rm -rf "$open"' EXIT
ditto -x -k "$1" "$open"
app="$open/Payload/Tiptop Remote.app" info="$open/Payload/Tiptop Remote.app/Info.plist"
[ -d "$app" ] && [ "$(ls "$open/Payload")" = "Tiptop Remote.app" ] || stop "There isn't exactly our app in it."
codesign --verify --deep --strict "$app" 2>/dev/null || stop "It isn't signed, or was changed afterwards."

says() { plutil -extract "$1" raw -o - "$info" 2>/dev/null || true; }
[ "$(says CFBundleIdentifier)" = com.biskremer.tiptop ] || stop "It has another identifier: $(says CFBundleIdentifier)."
[ "$(says CFBundleShortVersionString)" = "$3" ] || stop "It is version $(says CFBundleShortVersionString), not $3."
[ "$(says TiptopServer)" = "$2" ] || stop "It uses another server."
[ -n "$(says TiptopGoogleClient)" ] && [ "$(says TiptopAppleSignIn)" = YES ] || stop "Signing in with Google and Apple isn't both in it."
[ "$(says TiptopTestSignIn)" = NO ] || stop "Anyone could sign in as anyone (TIPTOP_TEST_SIGN_IN)."
[ -f "$app/PrivacyInfo.xcprivacy" ] || stop "The privacy manifest is missing."

codesign -d --entitlements - --xml "$app" >"$open/rights" 2>/dev/null
right() { plutil -extract "$1" raw -o - "$open/rights" 2>/dev/null || true; }
[ "$(right get-task-allow)" != true ] || stop "Other programs could read the keys from the memory of this copy (get-task-allow)."
# The keys and the account of a copy that came over the cable only stay when this is the same.
[ "$(right application-identifier)" = 28ZZZUC7C5.com.biskremer.tiptop ] || stop "It isn't signed for our team."
[ "$(right 'com\.apple\.developer\.applesignin.0')" = Default ] || stop "It was signed without the right to Sign in with Apple."
case "$(says TiptopPush) $(right aps-environment)" in
    "YES production"|"NO ") ;;
    *) stop "What it says about notifications (TIPTOP_PUSH) and what it was signed for don't fit the store.";;
esac

security cms -D -i "$app/embedded.mobileprovision" >"$open/profile" 2>/dev/null || stop "It has no provisioning profile."
! plutil -extract ProvisionedDevices raw -o - "$open/profile" >/dev/null 2>&1 || stop "Its profile is for single devices, not for the store."
codesign --verify -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.4] and certificate leaf[subject.OU] = "28ZZZUC7C5"' "$app" 2>/dev/null \
    || stop "It isn't signed with our team's certificate for the store."
echo "Version $3 for App Store Connect is right. Notifications: $(says TiptopPush)."
