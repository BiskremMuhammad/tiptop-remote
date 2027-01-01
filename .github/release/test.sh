#!/bin/bash
# Tries what release.yml uses, in repositories made for it.
set -euo pipefail
run=$(cd "$(dirname "$0")" && pwd)/version.sh
try=$(mktemp -d)
trap 'rm -rf "$try"' EXIT
cd "$try" && git init -q -b main && git config user.name test && git config user.email test@example.com && git config commit.gpgsign false && git config tag.gpgsign false
export GIT_COMMITTER_DATE
is() { [ "$2" = "$3" ] || { echo "$1: got \"$2\", wanted \"$3\"" >&2; exit 1; }; echo "ok: $1"; }
no() { local what=$1; shift; if "$@" >/dev/null 2>&1; then echo "$what: it didn't stop" >&2; exit 1; fi; echo "ok: $what"; }
commit() { GIT_COMMITTER_DATE=$1; git add -A && git commit -q --allow-empty -m x; }
number() { "$run" number | tr '\n' ' '; }

root=$(cd "$(dirname "$run")/../.." && pwd)
is 'Windows takes updates of the same key as the Mac' "$(sed -nE 's/^const KEY: &str = "(.*)";$/\1/p' "$root/packages/engine/src/updates.rs")" "$(sed -n 's/^TIPTOP_UPDATE_KEY = //p' "$root/apps/mac/Config/App.xcconfig")"

mkdir -p apps/mac/Tests apps/ios server
for app in mac ios; do printf 'base:\n    MARKETING_VERSION: "1.26.1229"\n    CURRENT_PROJECT_VERSION: 1\n' > apps/$app/project.yml; done
commit '2026-12-29T10:00:00Z'
is 'the day of the commit' "$(number)" 'version=1.26.1229 build=1 '
no 'no release to compare with' "$run" changed
git tag 'mac/v1.26.1229+1'
commit '2027-01-05T10:00:00Z'
is 'a day in January has four digits too' "$(number)" 'version=1.27.0105 build=2 '
commit '2027-01-06T01:00:00+0200'
is 'the day is UTC' "$(number)" 'version=1.27.0105 build=3 '
commit '2026-12-28T10:00:00Z'
is 'never below the name in the project files' "$(number)" 'version=1.26.1229 build=4 '

is 'nothing changed' "$("$run" changed 2>/dev/null)" release=no
echo x > README.md; echo x > apps/mac/README.md; echo x > apps/mac/Tests/a.swift; echo x > server/main.rs
commit '2027-01-06T10:00:00Z'
is 'only texts, tests and the server' "$("$run" changed 2>/dev/null)" release=no
echo x > apps/mac/App.swift; commit '2027-01-06T10:01:00Z'
echo y > README.md; commit '2027-01-06T10:02:00Z'
is 'an app change stays seen after a README merge' "$("$run" changed 2>/dev/null)" release=yes
git tag 'mac/v1.27.0106+6'; git tag 'mac/v1.26.1230+5' HEAD~2
is 'the highest build is the last release, not the last name' "$("$run" changed 2>/dev/null)" release=no

"$run" stamp 1.27.0106
is 'the version is in both files' "$(grep -h MARKETING apps/*/project.yml | sort -u)" '    MARKETING_VERSION: "1.27.0106"'
is 'a zero in front is no other kind of number, and the next day is higher' "$(number)" 'version=1.27.0106 build=7 '
no 'a day with three digits' "$run" stamp 1.27.106
"$run" stamp 1.27.0108; is 'the eighth is a number too' "$(number)" 'version=1.27.0108 build=7 '; "$run" stamp 1.27.0106
no 'something else than a version' "$run" stamp '1.27.0106"; x'
no 'no version' "$run" stamp

"$run" same 1.27.0106 6 'Mac=1.27.0106 6' 'iPhone=1.27.0106 6' 'Android=1.27.0106 6' 'Windows=1.27.0106 6' >/dev/null
echo 'ok: all four are the same'
no 'another build' "$run" same 1.27.0106 6 'Mac=1.27.0106 6' 'iPhone=1.27.0106 1' 'Android=1.27.0106 6' 'Windows=1.27.0106 6'
no 'one says nothing' "$run" same 1.27.0106 6 'Mac=1.27.0106 6' 'iPhone=1.27.0106 6' 'Android=' 'Windows=1.27.0106 6'
no 'one is missing' "$run" same 1.27.0106 6 'Mac=1.27.0106 6' 'iPhone=1.27.0106 6' 'Android=1.27.0106 6'
git clone -q --depth 1 "file://$try" "$try/shallow"
cd "$try/shallow" && no 'not all commits are there' "$run" number

# values.sh, with made-up values and a sum of its own.
mkdir "$try/values" && cp "$(dirname "$run")/values.sh" "$try/values/" && cd "$try/values"
export SERVER=https://api.example.com GOOGLE_APPLE=1-a.apps.googleusercontent.com GOOGLE_WEB=1-b.apps.googleusercontent.com GOOGLE_DESKTOP=1-c.apps.googleusercontent.com
no 'no approved sum' ./values.sh check
./values.sh sum >values.sha256 && ./values.sh check >/dev/null && echo 'ok: the approved values'
no 'another server' env SERVER=https://api.example.org ./values.sh check
no 'two ids that changed places' env GOOGLE_WEB="$GOOGLE_DESKTOP" GOOGLE_DESKTOP="$GOOGLE_WEB" ./values.sh check
no 'one is empty' env GOOGLE_WEB= ./values.sh sum
for bad in http://api.example.com https://api.example.com:8080 https://me@api.example.com 'https://api.example.com?x' https://api.example.com/ $'https://api.example.com\nGOOGLE_APPLE=x' "https://$(printf 'a%.0s' $(seq 130)).com"; do no "no server address: ${bad:0:40}" env SERVER="$bad" ./values.sh sum; done
no 'no approved values for notifications' env FIREBASE_APP=1 FIREBASE_KEY=2 FIREBASE_PROJECT=3 FIREBASE_NUMBER=4 ./values.sh check firebase
FIREBASE_APP=1 FIREBASE_KEY=2 FIREBASE_PROJECT=3 FIREBASE_NUMBER=4 ./values.sh sum firebase >firebase.sha256
FIREBASE_APP=1 FIREBASE_KEY=2 FIREBASE_PROJECT=3 FIREBASE_NUMBER=4 ./values.sh check firebase >/dev/null && ./values.sh check >/dev/null && echo 'ok: the approved values for notifications, beside the others'
no 'another project for notifications' env FIREBASE_APP=1 FIREBASE_KEY=2 FIREBASE_PROJECT=5 FIREBASE_NUMBER=4 ./values.sh check firebase
no 'one for notifications is empty' env FIREBASE_APP=1 FIREBASE_KEY= FIREBASE_PROJECT=3 FIREBASE_NUMBER=4 ./values.sh check firebase
printf '\x17%s\0' "$SERVER" >app; ./values.sh inside SERVER app >/dev/null && echo 'ok: it is in the app'
no 'another one is missing in the app' ./values.sh inside 'SERVER GOOGLE_WEB' app
printf '\x1b%s.org' "$SERVER" >app; no 'the app has a longer address' ./values.sh inside SERVER app

# whats_new.py. What ships, what doesn't, and what people read.
new=$(dirname "$run")/whats_new.py
mkdir "$try/new" && cd "$try/new" && git init -q -b main && git config user.name test && git config user.email test@example.com && git config commit.gpgsign false
write() { printf "# What's new\n\n%b" "$1" >WHATS_NEW.md; }
says() { local what=$1 words=$2 got; shift 2; if got=$("$@" 2>&1 >/dev/null); then echo "$what: it didn't stop" >&2; exit 1; fi; [[ $got == *"$words"* ]] || { echo "$what: it says \"$got\"" >&2; exit 1; }; echo "ok: $what"; }
last() { git rev-parse HEAD~"${1:-1}"; }
one='## 1.26.1231\n\n### New\n- Wake a Mac\n- See all screens\n\n### Fixed\n- Sound works again\n'
commit '2026-12-30T10:00:00Z'
write "$one"; commit '2026-12-31T10:00:00Z'
is 'the first version there ever was' "$("$new" ship "$(last)" 1.26.1231)" '1.26.1231 ships.'
is 'started again: the same' "$("$new" ship "$(last)" 1.26.1231)" '1.26.1231 ships.'
is 'for the stores' "$("$new" text)" $'New\n• Wake a Mac\n• See all screens\n\nFixed\n• Sound works again'
is 'for GitHub' "$("$new" markdown)" $'### New\n\n- Wake a Mac\n- See all screens\n\n### Fixed\n\n- Sound works again'
says 'another day than the commit' "today's is 1.27.0101" "$new" ship "$(last)" 1.27.0101
write "${one/works/plays}"; commit '2026-12-31T11:00:00Z'
says 'a corrected text ships nothing' 'was in WHATS_NEW.md before' "$new" ship "$(last)" 1.26.1231
write "## 1.26.1231 (2)\n### Fixed\n- One more thing\n\n$one"; commit '2026-12-31T12:00:00Z'
is 'a second one on the same day' "$("$new" ship "$(last)" 1.26.1231)" '1.26.1231 (2) ships.'
write "## 1.26.1231 (2)\n### Fixed\n- One more word\n\n$one"; commit '2026-12-31T12:30:00Z'
is 'it came in an earlier commit of the same push' "$("$new" ship "$(last 2)" 1.26.1231)" '1.26.1231 (2) ships.'
echo x >other; commit '2026-12-31T12:40:00Z'
says 'something else in the same push' "1 more, such as 'other'" "$new" ship "$(last 3)" 1.26.1231
git checkout -q -b ships && write "## 1.26.1231 (3)\n### Fixed\n- a\n\n$one" && commit '2026-12-31T12:50:00Z'
git checkout -q main && echo x >meanwhile && commit '2026-12-31T12:55:00Z' && git merge -q --no-ff -m x ships
is 'what others merged since the branch began is no matter' "$("$new" ship "$(last)" 1.26.1231)" '1.26.1231 (3) ships.'
says 'no such commit' "couldn't say" "$new" ship 1111111111111111111111111111111111111111 1.26.1231
long=$(printf 'a%.0s' {1..90})
write "## 1.26.1231\n### New\n- $long\n" && "$new" text >/dev/null && echo 'ok: a point of 90 letters'
wrong() { write "$3"; says "$1" "$2" "$new" text; }
wrong 'a point of 91' '91 letters' "## 1.26.1231\n### New\n- a$long\n"
wrong 'more than Google takes' '500 are the most' "## 1.26.1231\n### New\n$(for _ in 1 2 3 4 5 6; do printf -- '- %s\\n' "$long"; done)"
wrong 'groups in another order' 'in this order' '## 1.26.1231\n### Fixed\n- a\n### New\n- b\n'
wrong 'a group twice' 'only once' '## 1.26.1231\n### New\n- a\n### New\n- b\n'
wrong 'another group' 'the groups are' '## 1.26.1231\n### Changed\n- a\n'
wrong 'an empty group' 'is empty' '## 1.26.1231\n### New\n### Fixed\n- a\n'
wrong 'a version that says nothing' 'says nothing' "## 1.27.0101\n\n$one"
wrong 'a long dash' 'hyphen' '## 1.26.1231\n### New\n- a \xe2\x80\x93 b\n'
wrong 'a name that GitHub would call' 'only words' '## 1.26.1231\n### New\n- thanks @somebody\n'
wrong 'an address' 'no addresses' '## 1.26.1231\n### New\n- see https://example.com\n'
wrong 'a day with three digits' 'four digits' '## 1.27.101\n### New\n- a\n'
write "## 1.27.0101\n### New\n- a\n\n$one" && is 'January is newer than December' "$("$new" name)" 1.27.0101
wrong 'the newest at the bottom' 'on top' "$one\n## 1.27.0101\n### New\n- a\n"
wrong 'a version twice' 'only once' "$one\n$one"
wrong 'a point over two lines' 'each on one line' '## 1.26.1231\n### New\n- a\n  b\n'
wrong 'something else than a version' 'a version looks like' '## Next\n### New\n- a\n'
wrong 'no version' 'has no version' ''

# on-github.sh, with a pretend list and a pretend gh.
mkdir -p "$try/bin" "$try/there/.github" && cp -R "$(dirname "$run")" "$try/there/.github/release" && cd "$try/there"
git init -q -b main && git config user.name test && git config user.email test@example.com && git config commit.gpgsign false && git remote add origin "$try/there"
printf '#!/bin/bash\ncat "%s/list"\n' "$try" >"$try/bin/curl"
printf '#!/bin/bash\necho "$*" >>"%s/asked"\n[ "$2" != view ] || [ -e "%s/made" ]\n' "$try" "$try" >"$try/bin/gh"
chmod +x "$try/bin/"*
export PATH="$try/bin:$PATH"
list() { printf '<sparkle:version>%s</sparkle:version>\n<sparkle:shortVersionString>%s</sparkle:shortVersionString>\n' "$2" "$1" >"$try/list"; }
tell=$try/there/.github/release/on-github.sh
commit '2026-12-30T10:00:00Z'; write "$one"; commit '2026-12-31T10:00:00Z'; shipped=$(git rev-parse HEAD)
echo x >later; commit '2027-01-01T10:00:00Z'
list 1.26.1231 2
is 'it shows the text of the version that is out' "$("$tell" 2>/dev/null | head -4)" $'### New\n\n- Wake a Mac\n- See all screens'
no 'and asks GitHub for nothing' test -e "$try/asked"
"$tell" publish >/dev/null 2>&1
is 'it makes the release at the commit that was built' "$(tail -1 "$try/asked" | sed 's/ --title.*//')" "release create mac/v1.26.1231+2 --repo BiskremMuhammad/tiptop-remote --target $shipped"
touch "$try/made"; "$tell" publish >/dev/null 2>&1
is 'only once' "$(grep -c create "$try/asked")" 1
list 1.26.1230 1; says 'a version from before the file' 'there is no text' "$tell" publish
list 1.26.1230 2; says 'the list and the text name different versions' 'not for 1.26.1230' "$tell" publish
list 1.26.1231 9; says 'a build that main never had' 'No commit' "$tell" publish
echo >"$try/list"; says 'a list without a version' 'exactly one version' "$tell" publish

# The jobs of release.yml that send to the stores.
python3 "$(dirname "$run")/stores_test.py"
