#!/bin/bash
# So that nothing is tested twice, or without a reason. For ci.yml and windows.yml.
# A pull request tests only the platforms that read a file it changes. The one that ships, so changes WHATS_NEW.md, tests everything that main can't name as green.
# main tests nothing, but for three things: what ships, a server that isn't online yet, and new libraries, because only main fills the caches.
# Even then it leaves out what its pull request has just tested, and a pull request what main has:
# Each platform has a fingerprint of all files it reads. A run says in the name of its last job, "Tested: …", which fingerprints were green, and when.
# A platform is left out only when it was green with the very same fingerprint within a day: on main in the pull request that was merged or at the commit before,
# in a pull request to main at the commit of main that it would be merged to. Main passes on what it took over, with the hour of the test itself.
# Whatever can't be told, it tests.
#   look <workflow file> <platform>…   writes for each <platform>-key, <platform>-was when it is tested already, and <platform>-rest when there is no reason to
#   clean <platform>                   deletes what that platform says it doesn't read, before its tests. So a wrong list here makes them red.
set -euo pipefail

# What a platform doesn't read. Without a list it reads everything.
unread() {
    case $1 in
    apple) echo '^admin/|^apps/(windows|android)/|\.md$';;
    android) echo '^admin/|^apps/(windows|apple)/|^apps/(mac|ios)/(Sources|Tests)/|\.md$';;
    # licences.py looks into three files of the apps.
    rust) echo '^admin/|^apps/(android|apple)/|^apps/(mac|ios|windows)/(?!project\.yml$|build\.ps1$)|^packages/RemoteKit/(?!Package\.swift$)|^design/|\.md$';;
    container) echo '^admin/|^apps/|^packages/(RemoteKit|protocol)/|^licences/|^design/|\.md$';;
    windows) echo "${UNREAD:?}";;
    # What Windows reads, but doesn't draw. Nothing can check this list, so only what is sure stands here.
    pictures) echo "${UNREAD:?}"'|^(packages|server|licences)/|^Cargo\.(toml|lock)$|^rust-toolchain\.toml$|^Makefile$|^apps/windows/tests/|^\.github/(?!once|workflows/windows\.yml$)';;
    *) echo '(?!)';;
    esac
}
# $1: the platform. $2: the commit, if it isn't this one.
key() {
    git ls-tree -r -z "${2:-HEAD}" | U=$(unread "$1") perl -0ne 'print unless (split /\t/, s/\0$//r, 2)[1] =~ /$ENV{U}/' | sha256sum | cut -c1-32
}

# The newest run of this workflow for a commit, and what it says was green. $1: the commit. $2: pull_request or push.
said() {
    local run branch number repo="repos/$GITHUB_REPOSITORY"
    if [ "$2" = pull_request ]; then
        # A pull request to another branch may have been tested in another way.
        [ "$(gh api "$repo/commits/$1/pulls?per_page=100" -q 'length > 0 and length < 100 and all(.[]; .base.ref == "main")')" = true ] || return 0
    fi
    run=$(gh api "$repo/actions/workflows/$file/runs?head_sha=$1&event=$2&per_page=1$([ "$2" != push ] || echo '&branch=main')" \
        -q ".workflow_runs[0] | select(.head_sha == \"$1\" and .repository.id == $GITHUB_REPOSITORY_ID and .head_repository.id == $GITHUB_REPOSITORY_ID) | .id")
    [ -n "$run" ] || return 0
    if [ "$2" = pull_request ]; then
        # So for every one of the branch, and the one that was merged as this commit kept its aim.
        branch=$(gh api "$repo/actions/runs/$run" -q '.head_branch // "" | @uri')
        [ -n "$branch" ] || return 0
        number=$(gh api "$repo/pulls?state=all&head=${GITHUB_REPOSITORY%/*}:$branch&per_page=100" \
            -q "select(length < 100 and all(.[]; .base.ref == \"main\")) | map(select(.merged_at and .merge_commit_sha == \"$(git rev-parse HEAD)\")) | select(length == 1) | .[0].number")
        [[ $number =~ ^[0-9]+$ ]] || return 0
        [ "$(gh api "$repo/issues/$number/events?per_page=100" -q 'length > 0 and length < 100 and all(.[]; .event | contains("base") | not)')" = true ] || return 0
    fi
    gh api "$repo/actions/runs/$run/jobs?filter=latest&per_page=100" -q '.jobs[] | select(.conclusion == "success" and (.name | startswith("Tested: "))) | .name'
}

# Whether there is no reason to test this platform now. Whatever can't be told is one.
rests() {
    git rev-parse -q --verify HEAD^1 >/dev/null && git diff --quiet HEAD^1 HEAD -- WHATS_NEW.md || return 1
    if [ "$GITHUB_EVENT_NAME" = pull_request ]; then
        # It is checked out as it would be merged. The commit before that is main.
        [ "${GITHUB_BASE_REF:-}" = main ] && git rev-parse -q --verify HEAD^2 >/dev/null && [ "$(key "$1")" = "$(key "$1" HEAD^1)" ]
    else
        # Exactly one merge came, or WHATS_NEW.md may have changed in another one of them.
        [ "$GITHUB_EVENT_NAME $GITHUB_REF" = "push refs/heads/main" ] && [ "$(git rev-parse HEAD^1)" = "${BEFORE:-}" ] && [ -z "${SERVER_WAITS:-}" ] || return 1
        [ "$1" = pictures ] || git diff --quiet HEAD^1 HEAD -- Cargo.lock rust-toolchain.toml
    fi
}

case "${1:-}" in
look)
    file=$2; shift 2
    now=$(($(date +%s) / 3600)) green=
    if merged=$(git rev-parse -q --verify HEAD^2) && before=$(git rev-parse -q --verify HEAD^1); then
        case "$GITHUB_EVENT_NAME $GITHUB_REF ${GITHUB_BASE_REF:-}" in
        "push refs/heads/main "*)
            # Only main fills the caches that all pull requests start from.
            if git diff --quiet HEAD^1 HEAD -- Cargo.lock rust-toolchain.toml 'apps/windows/*.csproj' 'apps/android/*.kts' apps/android/gradle; then
                green="$(said "$merged" pull_request || true) $(said "$before" push || true)"
            fi;;
        # It is checked out as it would be merged, so the commit before is main.
        "pull_request refs/pull/"*" main") green=$(said "$before" push || true);;
        esac
    fi
    for platform; do
        key=$(key "$platform") was=
        [[ $key =~ ^[0-9a-f]{32}$ ]] || { echo "No fingerprint for $platform." >&2; exit 1; }
        for one in $(grep -oE "\b$platform $key@[0-9]+" <<<"$green" | cut -d @ -f 2 | sort -rn); do
            [ "$one" -gt "$now" ] || [ $((now - one)) -gt 24 ] || { was=$key@$one; break; }
        done
        echo "$platform-key=$key@$now"
        echo "$platform-was=$was"
        if [ -n "$was" ]; then echo "$platform: the same files were green already" >&2
        elif rests "$platform"; then echo "$platform-rest=yes"; echo "$platform: no reason to test it now" >&2
        else echo "$platform: to be tested" >&2; fi
    done;;
clean) git ls-files -z | U=$(unread "$2") perl -0ne 'print if s/\0$//r =~ /$ENV{U}/' | xargs -0 rm -f -- ;;
*) sed -n '2,12s/^# \{0,1\}//p' "$0"; exit 1;;
esac
