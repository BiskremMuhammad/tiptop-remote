#!/bin/bash
# Tries once.sh with a small repo and a pretend GitHub.
set -euo pipefail
once=$(cd "$(dirname "$0")" && pwd)/once.sh work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
command -v sha256sum >/dev/null || sha256sum() { shasum -a 256; }
export -f sha256sum 2>/dev/null || true
mkdir -p "$work/bin" "$work/repo/apps/windows" "$work/repo/apps/android" "$work/repo/packages" "$work/github"
cat >"$work/bin/gh" <<'G'
#!/bin/bash
# gh api <address> -q <what>: answers from files named after the question.
[ ! -e "$GITHUB_FILES/broken" ] || exit 1
case $2 in
*/pulls\?state=all\&head=we:a%2Fchange\&*) file=branch;;
*/commits/*/pulls*) file=pulls;;
*/issues/7/events*) file=events;;
*/runs/1) file=run;;
*event=pull_request*) file=run-pr;;
*event=push*) file=run-main;;
*/runs/1/jobs*) file=jobs-pr;;
*/runs/2/jobs*) file=jobs-main;;
esac
jq -r "$4" "$GITHUB_FILES/$file"
G
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" GITHUB_FILES="$work/github" GITHUB_REPOSITORY=we/app GITHUB_REPOSITORY_ID=5 GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main UNREAD='^apps/android/|\.md$'
export GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@b GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@b GIT_CONFIG_GLOBAL=/dev/null
cd "$work/repo" && git init -q -b main
put() { echo "$2" >"$1"; git add -A; git commit -q -m "$1"; }
put packages/all 1; put Cargo.lock 1; put apps/windows/w 1; put apps/android/a 1; put "apps/windows/a name.md" 1
git switch -q -c change; put apps/android/a 2; git switch -q main; put "apps/windows/a name.md" 2; git merge -q --no-ff change -m merge

now=$(($(date +%s) / 3600)) bad=
look() { "$once" look ci.yml apple windows rust 2>/dev/null; }
key() { look | sed -nE "s/^$1-key=(.*)@.*/\1/p"; }
# The world: the pull request's run says $1, the one before on main says $2.
world() {
    rm -f "$GITHUB_FILES"/*
    echo '[{"base": {"ref": "main"}}]' >"$GITHUB_FILES/pulls"
    echo '{"head_branch": "a/change"}' >"$GITHUB_FILES/run"
    jq -n --arg sha "$(git rev-parse HEAD)" '[{number: 7, base: {ref: "main"}, merged_at: "today", merge_commit_sha: $sha}, {number: 6, base: {ref: "main"}, merged_at: null, merge_commit_sha: "0"}]' >"$GITHUB_FILES/branch"
    echo '[{"event": "ready_for_review"}, {"event": "merged"}]' >"$GITHUB_FILES/events"
    jq -n --arg sha "$(git rev-parse HEAD^2)" '{workflow_runs: [{id: 1, head_sha: $sha, repository: {id: 5}, head_repository: {id: 5}}]}' >"$GITHUB_FILES/run-pr"
    jq -n --arg sha "$(git rev-parse HEAD^1)" '{workflow_runs: [{id: 2, head_sha: $sha, repository: {id: 5}, head_repository: {id: 5}}]}' >"$GITHUB_FILES/run-main"
    jq -n --arg n "$1" '{jobs: [{name: "apple", conclusion: "success"}, {name: $n, conclusion: "success"}]}' >"$GITHUB_FILES/jobs-pr"
    jq -n --arg n "$2" '{jobs: [{name: $n, conclusion: "success"}]}' >"$GITHUB_FILES/jobs-main"
}
# $1: what is tried. $2: the platforms that main leaves out.
is() {
    local left; left=$(look | sed -nE 's/^([a-z]+)-was=.+/\1/p' | paste -sd ' ' -)
    if [ "$left" = "$2" ]; then echo "ok     $1"; else echo "FAILED $1: \"$left\" instead of \"$2\""; bad=1; fi
}
world "Tested: nothing" ""; A=$(key apple) W=$(key windows) R=$(key rust)
all="Tested: apple $A@$now, windows $W@$now, rust $R@$now"
world "$all" ""; is "the pull request tested the same files" "apple windows rust"
world "" "$all"; is "so did the commit before" "apple windows rust"
world "Tested: apple $A@$now, windows no, rust $R@$now" ""; is "one was red or left out" "apple rust"
world "Tested: apple $R@$now, windows ${W%?}@$now, rust $A@$now" ""; is "other fingerprints" ""
world "Tested: apple $A@$((now - 24)), windows $W@$((now - 25)), rust $R@$((now + 1))" ""; is "a day old, older, and from tomorrow" "apple"
world "Not $all" ""; is "a job with another name" ""
world "$all" ""; sed -i.bak 's/"success"/"failure"/' "$GITHUB_FILES/jobs-pr"; is "the job wasn't green" ""
world "$all" ""; echo '[{"base": {"ref": "main"}}, {"base": {"ref": "other"}}]' >"$GITHUB_FILES/pulls"; is "the same commit was also aimed at another branch" ""
world "$all" ""; echo '[]' >"$GITHUB_FILES/pulls"; is "no pull request" ""
# $1: a file of that world. $2: how it is changed.
but() { jq "$2" "$GITHUB_FILES/$1" >"$GITHUB_FILES/new"; mv "$GITHUB_FILES/new" "$GITHUB_FILES/$1"; }
world "$all" ""; but branch '.[1].base.ref = "other"'; is "every one of the branch counts" ""
world "$all" ""; but events '. + [{event: "base_ref_changed"}]'; is "its aim was changed" ""
world "$all" ""; but events '. + [{event: "automatic_base_change_succeeded"}]'; is "GitHub changed its aim" ""
world "$all" ""; but branch '.[0].merge_commit_sha = "0"'; is "another one was merged" ""
world "$all" ""; but branch '.[0].merged_at = null'; is "it wasn't merged" ""
world "$all" ""; but branch '[]'; is "none of that branch" ""
world "$all" ""; but branch '. + [range(98) as $i | .[1]]'; is "more of them than one answer holds" ""
world "$all" ""; but events '[range(100) | {event: "labeled"}]'; is "more happened than one answer holds" ""
world "$all" ""; but events '[]'; is "nothing is said about it" ""
world "$all" ""; but run '.head_branch = null'; is "a run without a branch" ""
world "$all" ""; echo '{"message": "no"}' >"$GITHUB_FILES/events"; is "no right to ask what happened" ""
world "$all" ""; sed -i.bak 's/"id": 5/"id": 6/' "$GITHUB_FILES/run-pr"; is "somebody's copy of the repo" ""
world "$all" ""; echo '{"workflow_runs": []}' >"$GITHUB_FILES/run-pr"; is "no run" ""
world "$all" ""; touch "$GITHUB_FILES/broken"; is "GitHub doesn't answer" ""
world "$all" "$all"
GITHUB_REF=refs/heads/other is "another branch than main" ""
GITHUB_EVENT_NAME=pull_request is "in a pull request itself" ""
[ "$W" != "$R" ] && [ "$A" != "$W" ] || { echo "FAILED different platforms read different files"; bad=1; }

# After the next merge: only Windows changed.
git switch -q -c next; put apps/windows/w 2; git switch -q main; git merge -q --no-ff next -m merge
world "" "$all"; is "the next merge changes only Windows" "apple"
git switch -q -c lock; put Cargo.lock 2; git switch -q main; git merge -q --no-ff lock -m merge
world "" ""; all="Tested: apple $(key apple)@$now, windows $(key windows)@$now, rust $(key rust)@$now"
world "$all" ""; is "other libraries: main fills the caches" ""
put packages/all 2; world "" "" 2>/dev/null || true; is "a commit that is no merge" ""
"$once" clean windows; [ "$(git status --short | paste -sd , -)" = ' D apps/android/a, D "apps/windows/a name.md"' ] && echo "ok     it deletes only what isn't read" || { git status --short; echo "FAILED it deletes only what isn't read"; bad=1; }
[ -z "$bad" ] || exit 1
