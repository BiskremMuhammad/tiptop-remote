#!/bin/bash
# What release-number.sh lets through, in small repositories of its own. Part of "make test-updates".
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
unset XCODE_XCCONFIG_FILE
export GIT_AUTHOR_NAME=Try GIT_AUTHOR_EMAIL=try@example.com GIT_COMMITTER_NAME=Try GIT_COMMITTER_EMAIL=try@example.com GIT_CONFIG_GLOBAL=/dev/null
result=0
# $1: what it is. $2: what has to be in the answer. Then the command.
gives() { local what=$1 want=$2 got; shift 2; got=$("$@" 2>&1) || true; if grep -qF -- "$want" <<<"$got"; then echo "ok     $what"; else echo "FAILED $what: $got"; result=1; fi; }
refuses() { local what=$1; if "${@:3}" >/dev/null 2>&1; then echo "FAILED $what: it was let through"; result=1; else gives "$@"; fi; }
key() { sed -i '' "s|^TIPTOP_UPDATE_KEY =.*|TIPTOP_UPDATE_KEY =$1|" apps/mac/Config/App.xcconfig; git commit -qam key; git push -q origin HEAD:"$2"; }

git init -q --bare -b main hub && git init -q -b main copy && cd copy && git remote add origin ../hub
mkdir -p apps/mac/Scripts apps/mac/Config && cp "$here/../Scripts/release-number.sh" apps/mac/Scripts/
echo "TIPTOP_UPDATE_KEY =" >apps/mac/Config/App.xcconfig
git add . && git commit -qm one && git push -q origin main
check=apps/mac/Scripts/release-number.sh
from_file() { XCODE_XCCONFIG_FILE=/somewhere.xcconfig "$check" source "$1"; }

gives "main without a key: its number, and a warning" "never update itself" "$check" source main
gives "without a key a number from outside goes on working" "1" from_file main
key " abc=" main
gives "main with a key: the count of the commits" "2" "$check" source main
refuses "with a key, a number from outside" "XCODE_XCCONFIG_FILE is set" from_file main
refuses "another branch" "only from main or from a branch named release/" "$check" source mine
touch new; refuses "something that isn't committed" "aren't committed" "$check" source main; rm new
git commit -q --allow-empty -m "only here"
refuses "a commit that isn't at GitHub" "This isn't main" "$check" source main
git switch -q -c release/try && git push -q origin release/try
gives "a release branch as it is at GitHub" "3" "$check" source release/try
refuses "a release branch taken for main" "This isn't main" "$check" source main
git clone -q --depth 1 "file://$work/hub" ../short
in_short() { cd ../short && "$check" source main; }
refuses "a copy without all commits" "doesn't have them all" in_short

app=../Try.app; mkdir -p $app/Contents
plist() { plutil -create xml1 $app/Contents/Info.plist; plutil -insert CFBundleVersion -string "$1" $app/Contents/Info.plist; plutil -insert SUPublicEDKey -string "$2" $app/Contents/Info.plist; }
plist 3 abc=; if "$check" made $app 3; then echo "ok     the finished app with the right number"; else echo "FAILED the finished app with the right number"; result=1; fi
plist 2 abc=; refuses "the finished app with another number" "another build number" "$check" made $app 3
plist 3 def=; refuses "the finished app with another key" "isn't the one in App.xcconfig" "$check" made $app 3
exit $result
