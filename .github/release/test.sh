#!/bin/bash
# Tries version.sh in a repository made for it.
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

mkdir -p apps/mac/Tests apps/ios server
for app in mac ios; do printf 'base:\n    MARKETING_VERSION: "1.26.1229"\n    CURRENT_PROJECT_VERSION: 1\n' > apps/$app/project.yml; done
commit '2026-12-29T10:00:00Z'
is 'the day of the commit' "$(number)" 'version=1.26.1229 build=1 '
no 'no release to compare with' "$run" changed
git tag 'mac/v1.26.1229+1'
commit '2027-01-05T10:00:00Z'
is 'a day in January has no zero in front' "$(number)" 'version=1.27.105 build=2 '
commit '2027-01-06T01:00:00+0200'
is 'the day is UTC' "$(number)" 'version=1.27.105 build=3 '
commit '2026-12-28T10:00:00Z'
is 'never below the name in the project files' "$(number)" 'version=1.26.1229 build=4 '

is 'nothing changed' "$("$run" changed 2>/dev/null)" release=no
echo x > README.md; echo x > apps/mac/README.md; echo x > apps/mac/Tests/a.swift; echo x > server/main.rs
commit '2027-01-06T10:00:00Z'
is 'only texts, tests and the server' "$("$run" changed 2>/dev/null)" release=no
echo x > apps/mac/App.swift; commit '2027-01-06T10:01:00Z'
echo y > README.md; commit '2027-01-06T10:02:00Z'
is 'an app change stays seen after a README merge' "$("$run" changed 2>/dev/null)" release=yes
git tag 'mac/v1.27.106+6'; git tag 'mac/v1.26.1230+5' HEAD~2
is 'the highest build is the last release, not the last name' "$("$run" changed 2>/dev/null)" release=no

"$run" stamp 1.27.106
is 'the version is in both files' "$(grep -h MARKETING apps/*/project.yml | sort -u)" '    MARKETING_VERSION: "1.27.106"'
no 'something else than a version' "$run" stamp '1.27.106"; x'
no 'no version' "$run" stamp

"$run" same 1.27.106 6 'Mac=1.27.106 6' 'iPhone=1.27.106 6' 'Android=1.27.106 6' 'Windows=1.27.106 27.106.6.0' >/dev/null
echo 'ok: all four are the same'
no 'another build' "$run" same 1.27.106 6 'Mac=1.27.106 6' 'iPhone=1.27.106 1' 'Android=1.27.106 6' 'Windows=1.27.106 27.106.6.0'
no 'one says nothing' "$run" same 1.27.106 6 'Mac=1.27.106 6' 'iPhone=1.27.106 6' 'Android=' 'Windows=1.27.106 27.106.6.0'
no 'one is missing' "$run" same 1.27.106 6 'Mac=1.27.106 6' 'iPhone=1.27.106 6' 'Android=1.27.106 6'
git clone -q --depth 1 "file://$try" "$try/shallow"
cd "$try/shallow" && no 'not all commits are there' "$run" number
