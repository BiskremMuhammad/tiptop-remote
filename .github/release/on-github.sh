#!/bin/bash
# Puts what is new on https://github.com/BiskremMuhammad/tiptop-remote/releases, once everybody can have the Mac version. Run by a person who may
# write there, so that no job needs that right. Which version is out, the public list says. Its text comes from the commit it was built from.
#   on-github.sh           shows what it would say
#   on-github.sh publish   says it
set -euo pipefail
stop() { echo "$1" >&2; exit 1; }
[ $# = 0 ] || [ "$*" = publish ] || { sed -n '4,5s/^# *//p' "$0"; exit 2; }
repo=BiskremMuhammad/tiptop-remote here=$(cd "$(dirname "$0")" && pwd)
list=$(curl -sSf -m 30 https://updates.tiptop.biskremer.com/mac.xml) || stop "The public list doesn't answer."
version=$(sed -nE 's/.*<sparkle:shortVersionString>([0-9]+\.[0-9]+\.[0-9]+)<.*/\1/p' <<<"$list")
build=$(sed -nE 's/.*<sparkle:version>([0-9]+)<.*/\1/p' <<<"$list")
[[ $version =~ ^[0-9.]+$ && $build =~ ^[0-9]+$ ]] || stop "The public list doesn't name exactly one version."
echo "Everybody can have $version ($build)." >&2

cd "$here" && git fetch -q origin main
# The build number is the number of commits, so it names the commit.
commit=
for one in $(git rev-list --first-parent FETCH_HEAD); do
    count=$(git rev-list --count "$one")
    [ "$count" -gt "$build" ] || { [ "$count" != "$build" ] || commit=$one; break; }
done
[ -n "$commit" ] || stop "No commit on main has the number $build."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
git -C "$here" show "$commit:WHATS_NEW.md" >WHATS_NEW.md 2>/dev/null || stop "$version ($build) is from before WHATS_NEW.md, so there is no text for it."
name=$("$here/whats_new.py" name)
[ "${name%% *}" = "$version" ] || stop "The text at that commit is for $name, not for $version."
{ "$here/whats_new.py" markdown; printf '\nTiptop on your Mac updates itself. New here? Get it at https://tiptop.biskremer.com\n'; } >text
tag="mac/v$version+$build"
printf '%s, at %s\n\n' "$tag" "$commit" >&2
cat text
[ "${1:-}" = publish ] || { printf '\nNothing was published. To do it: on-github.sh publish\n' >&2; exit 0; }
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then echo "It is there already." >&2; exit 0; fi
gh release create "$tag" --repo "$repo" --target "$commit" --title "Tiptop Remote $version" --notes-file text --latest
