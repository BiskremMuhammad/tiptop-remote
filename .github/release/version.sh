#!/bin/bash
# For release.yml: one version for all four apps, from the commit itself, so that every job and every new try gets the same. See VERSIONING.md.
# number   writes version=… and build=…: the day of the commit (UTC), and the number of commits. Never a name below the one in the project files.
# changed  whether anything in the apps is different from the last release. Writes release=yes or release=no.
# stamp <version>   writes it into the project files of this copy. Android and Windows read it from there too.
# same <version> <build> <name>=<what is in the finished app>…   stops unless all are right.
set -euo pipefail
stop() { echo "$1" >&2; exit 1; }
files="apps/mac/project.yml apps/ios/project.yml"
named() { sed -nE 's/.*MARKETING_VERSION: "(.*)"/\1/p' "$1"; }

case "${1:-}" in
number)
    [ "$(git rev-parse --is-shallow-repository)" = false ] || stop "The build number counts every commit, and this copy doesn't have them all."
    old=$(named apps/mac/project.yml)
    [[ $old =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || stop "No version in apps/mac/project.yml."
    major=${BASH_REMATCH[1]} was=$((BASH_REMATCH[2] * 10000 + BASH_REMATCH[3]))
    day=$(TZ=UTC git log -1 --format=%cd --date=format-local:%y%m%d)
    is=$((10#$day))
    [ $is -ge $was ] || is=$was
    echo "version=$major.$((is / 10000)).$((is % 10000))"
    echo "build=$(git rev-list --count HEAD)";;
changed)
    # The Mac's are the only releases with a tag so far. The number after the + is the build.
    last=$(git tag --list 'mac/v*' --merged HEAD | sed -nE 's/^(.*\+)([0-9]+)$/\2 \1\2/p' | sort -n | tail -1 | cut -d ' ' -f 2)
    [ -n "$last" ] || stop "There is no tag of an earlier release."
    echo "Compared with $last" >&2
    if git diff --quiet "$last" HEAD -- apps packages Cargo.toml Cargo.lock rust-toolchain.toml global.json \
        ':(exclude,glob)**/*.md' ':(exclude,glob)**/[Tt]ests/**' ':(exclude,glob)**/UITests/**' ':(exclude,glob)**/src/*[tT]est/**'
    then echo release=no; else [ $? = 1 ] || stop "Git couldn't compare them."; echo release=yes; fi;;
stamp)
    [[ ${2:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || stop "That is no version."
    for file in $files; do
        V=$2 perl -pi -e 's/(MARKETING_VERSION: )"[^"]*"/$1"$ENV{V}"/' "$file"
        [ "$(named "$file")" = "$2" ] || stop "The version didn't get into $file."
    done;;
same)
    version=$2 build=$3 bad=
    shift 3
    [ $# = 4 ] || stop "There have to be four apps."
    for app; do
        name=${app%%=*} wanted="$version $build"
        # The Store wants four parts, and keeps the last for itself.
        [ "$name" != Windows ] || wanted="$version ${version#*.}.$build.0"
        if [ "${app#*=}" = "$wanted" ]; then echo "$name: ${app#*=}"; else echo "$name: \"${app#*=}\" instead of \"$wanted\"" >&2; bad=1; fi
    done
    [ -z "$bad" ] || stop "They don't have the same version, so none of them goes out.";;
*) stop "number, changed, stamp or same?";;
esac
