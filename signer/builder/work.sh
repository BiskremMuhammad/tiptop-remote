#!/bin/bash
# What the closed user does, one step at a time. build.sh ends and empties everything around it.
#   work.sh <root's folder, with Xcode, xcodegen and values> <its own folder> fetch|mac|ios <commit>
set -euo pipefail
here=$1 W=$2 what=$3 commit=$4
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C HOME=$W/home CFFIXED_USER_HOME=$W/home TMPDIR=$W/tmp/ DEVELOPER_DIR=$here/Xcode.app/Contents/Developer
export GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
USER=$(id -un); export USER LOGNAME=$USER
umask 022; cd "$W"
# source: the address of our code. And the same values that release.yml gives to the apps. The address of the list stands in the code itself.
# shellcheck source=/dev/null
. "$here/values"
: "${source:?}" "${server:?}" "${google:?}"
# launchd lets a job open only 256 files.
ulimit -S -n 4096
# Xcode starts a sandbox of its own for some steps, and one doesn't go inside another. So those are off, and this one is around all of it.
closed() { sandbox-exec -p '(version 1)(allow default)(deny network*)' "$@"; }
project() { (cd "$W/src/apps/$1" && closed "$here/xcodegen/bin/xcodegen" generate --quiet); }
case $what in
fetch)
    # The whole line of commits, because their count is the build's number, but only the files of this one.
    git init -q src; cd src
    git remote add origin "$source"
    git fetch -q --no-tags --filter=blob:none origin "$commit"
    git checkout -q --detach "$commit"
    # git compares every file with its sum, and the commit's name is the sum of all of them.
    [ "$(git rev-parse HEAD)" = "$commit" ] || { echo "This isn't the commit."; exit 1; }
    # When main wants another Xcode, GitHub builds until this Mac has it too.
    is=$(xcodebuild -version | tr '\n' ' ')
    wants=$(sed -nE 's/^version=([0-9.]+) build=([0-9A-Za-z]+)$/Xcode \1 Build version \2 /p' .github/xcode.sh)
    # build.sh reads this line.
    [ "$is" = "$wants" ] || { echo "Here is \"$is\"."; echo "another $(sed -E 's/^Xcode ([^ ]+) Build version ([^ ]+) $/Xcode: \1 (\2)/' <<<"$wants")"; exit 9; }
    # Sparkle, by the commit that the project names. Xcode compares the program in it with the sum that stands there.
    project mac
    cd "$W/src/apps/mac"
    xcodebuild -resolvePackageDependencies -project Tiptop.xcodeproj -scheme Tiptop -clonedSourcePackagesDirPath "$W/packages-mac" -packageCachePath "$W/tmp/packages" -derivedDataPath "$W/tmp/resolve";;
mac | ios)
    case $what in mac) platform=macOS made=Release info=Contents/Info.plist;; ios) platform=iOS made=Release-iphoneos info=Info.plist;; esac
    # As release.yml: the version from WHATS_NEW.md, the count of commits, and both are then in the finished app.
    is=$(cd src && closed .github/release/version.sh number)
    version=$(sed -n 's/^version=//p' <<<"$is") number=$(sed -n 's/^build=//p' <<<"$is")
    [ "$number" = "$(git -C src rev-list --count HEAD)" ] || { echo "The number isn't the count of commits."; exit 1; }
    (cd src && closed .github/release/version.sh stamp "$version")
    updates=$(sed -n 's/^UPDATES := //p' src/Makefile); [ -n "$updates" ] || { echo "The address of the list isn't in the code."; exit 1; }
    project "$what"
    cd "$W/src/apps/$what"
    # shellcheck disable=SC2016 # Xcode reads these. $() keeps its settings from taking // for a comment.
    closed xcodebuild -project Tiptop.xcodeproj -scheme Tiptop -configuration Release -destination "generic/platform=$platform" \
        -derivedDataPath "$W/$what" -clonedSourcePackagesDirPath "$W/packages-$what" -disableAutomaticPackageResolution -skipPackageUpdates -IDEPackageSupportDisableManifestSandbox=1 \
        CURRENT_PROJECT_VERSION="$number" CODE_SIGNING_ALLOWED=NO TIPTOP_SERVER="${server/\/\///\$()/}" TIPTOP_UPDATES="${updates/\/\///\$()/}" TIPTOP_GOOGLE_CLIENT="$google" \
        TIPTOP_APPLE_SIGN_IN=YES TIPTOP_PUSH=YES 'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox' -quiet build
    app="$W/$what/Build/Products/$made/Tiptop Remote.app"
    says() { [ "$(plutil -extract "$1" raw "$app/$info")" = "$2" ] || { echo "The finished app has another $1."; exit 1; }; }
    says TiptopServer "$server"; says TiptopGoogleClient "$google"; says TiptopAppleSignIn YES; says TiptopPush YES; says TiptopTestSignIn NO
    says CFBundleShortVersionString "$version"; says CFBundleVersion "$number"
    [ "$what" = ios ] || says SUFeedURL "$updates"
    closed "$W/src/.github/release/zip.sh" "$app" "$app/$info" "$W/$what.zip";;
*) exit 1;;
esac
