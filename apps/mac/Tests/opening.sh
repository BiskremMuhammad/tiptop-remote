#!/bin/sh
# make test-opening: the computer that was pressed is the one that opens, in the list and in the carousel.
# $1: the finished debug app. It presses its own window, behind all others, and prints what the window says.
set -eu
# The marks around a name.
bare=$(printf 's/\342\201\250//g;s/\342\201\251//g')
app=$1; folder=$(mktemp -d); result=0; count=0
trap 'rm -rf "$folder"' EXIT

# $1: what it proves. $2: 1 for the list. $3: the steps. $4: the computers it may be. The first "says" is the question, the second the open computer.
try() {
    count=$((count + 1)); out=$folder/$count
    open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_COMPUTERS=8 --env "TIPTOP_STEPS=wait:2500 $3" "$app" --args -homeIsList "$2"
    asked=$(sed -n 's/.*Touch ID to open \([^|]*[^| ]\).*/\1/p' "$out" | head -1 | sed "$bare")
    opened=$(tail -1 "$out")
    if grep '^never said' "$out"; then echo "FAILED $1: it never came"; result=1; return; fi
    for name in $4; do
        name=$(echo "$name" | tr _ ' ')
        [ "$asked" = "$name" ] && case "$opened" in "says $name |"*) echo "ok     $1: $name"; return;; esac
    done
    echo "FAILED $1: asked for \"$asked\", then $opened"; result=1
}

both="MacBook_Air MacBook_Pro"; then="says:Touch_ID_to_open wait:2500 says:Leave"
try "two rows at the same moment" 1 "press:MacBook_Air,MacBook_Pro $then" "$both"
try "and the other way round" 1 "press:MacBook_Pro,MacBook_Air $then" "$both"
try "Return on the row that is marked" 1 "arrow:down,3 return $then" "MacBook_Pro"
try "Return after going back up" 1 "arrow:down,3 arrow:up,1 return $then" "MacBook_Air"
try "Return on the one in front" 0 "arrow:right,2 wait:800 return $then" "MacBook_Pro"
try "Return after going back" 0 "arrow:right,2 wait:800 arrow:left,1 wait:800 return $then" "MacBook_Air"

# Return right after a computer closed is still meant for that computer.
out=$folder/left
open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_COMPUTERS=8 --env "TIPTOP_STEPS=wait:2500 return wait:2500 says:Leave press:Leave return wait:1500 says" "$app" --args -homeIsList 0
case "$(tail -1 "$out")" in *Leave*|*"to open"*) echo "FAILED Return right after leaving: $(tail -1 "$out")"; result=1;; "says "*) echo "ok     Return right after leaving";; *) echo "FAILED Return right after leaving: nothing was said"; result=1;; esac

# Behind a question about the account, Return opens nothing and answers nothing.
for list in 0 1; do for page in request approve code agreed ended recovery; do
    out=$folder/$page$list
    open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_ACCOUNT=$page --env "TIPTOP_STEPS=wait:2500 says arrow:down,1 arrow:right,1 return wait:300 open wait:1500 open says" "$app" --args -homeIsList $list
    if [ "$(grep -c '^open nothing' "$out")" = 2 ] && [ "$(grep '^says' "$out" | sort -u | wc -l)" -eq 1 ]; then echo "ok     Return behind $page, list $list"
    else echo "FAILED Return behind $page, list $list:"; cat "$out"; result=1; fi
done; done
exit $result
