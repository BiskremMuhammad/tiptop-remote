#!/bin/bash
# So that main doesn't test again what its pull request has just tested. For ci.yml and windows.yml.
# Each platform has a fingerprint of all files it reads. A run says in the name of its last job, "Tested: …", which fingerprints were green, and when.
# On main a platform is left out only when the pull request that was merged, or the commit before, was green with the very same fingerprint within a day.
# Whatever can't be told, it tests.
#   look <workflow file> <platform>…   writes for each <platform>-key, and <platform>-was when it is tested already
#   clean <platform>                   deletes what that platform says it doesn't read, before its tests. So a wrong list here makes them red.
set -euo pipefail

# What a platform doesn't read. Without a list it reads everything.
unread() {
    case $1 in
    apple) echo '^apps/(windows|android)/|\.md$';;
    android) echo '^apps/(windows|apple)/|^apps/(mac|ios)/(Sources|Tests)/|\.md$';;
    windows) echo "${UNREAD:?}";;
    *) echo '(?!)';;
    esac
}
key() {
    git ls-tree -r -z HEAD | U=$(unread "$1") perl -0ne 'print unless (split /\t/, s/\0$//r, 2)[1] =~ /$ENV{U}/' | sha256sum | cut -c1-32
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

case "${1:-}" in
look)
    file=$2; shift 2
    now=$(($(date +%s) / 3600)) green=
    if [ "$GITHUB_EVENT_NAME" = push ] && [ "$GITHUB_REF" = refs/heads/main ] && merged=$(git rev-parse -q --verify HEAD^2) && before=$(git rev-parse -q --verify HEAD^1); then
        # Only main fills the caches that all pull requests start from.
        if git diff --quiet HEAD^1 HEAD -- Cargo.lock rust-toolchain.toml 'apps/windows/*.csproj' 'apps/android/*.kts' apps/android/gradle; then
            green="$(said "$merged" pull_request || true) $(said "$before" push || true)"
        fi
    fi
    for platform; do
        key=$(key "$platform") was=
        [[ $key =~ ^[0-9a-f]{32}$ ]] || { echo "No fingerprint for $platform." >&2; exit 1; }
        for one in $(grep -oE "\b$platform $key@[0-9]+" <<<"$green" | cut -d @ -f 2 | sort -rn); do
            [ "$one" -gt "$now" ] || [ $((now - one)) -gt 24 ] || { was=$key@$one; break; }
        done
        echo "$platform-key=$key@$now"
        echo "$platform-was=$was"
        echo "$platform: $([ -n "$was" ] && echo "the same files were green already" || echo "to be tested")" >&2
    done;;
clean) git ls-files -z | U=$(unread "$2") perl -0ne 'print if s/\0$//r =~ /$ENV{U}/' | xargs -0 rm -f -- ;;
*) sed -n '2,8s/^# \{0,1\}//p' "$0"; exit 1;;
esac
