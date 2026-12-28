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
# While a computer is open: what is pressed for a question of this Mac doesn't reach it, nothing stays down there, and afterwards the keys are its own again.
# Return is let go only after the question went. 4, 18, 19 and 225 are A, O, P and shift.
for ask in "p request Is_this_new" "o pairing open_this_Mac"; do
    set -- $ask; heard=$folder/heard$1; out=$folder/keys$1; [ "$1" = p ] && usage=19 || usage=18
    open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_ACCOUNT=devices --env "TIPTOP_HEARD=$heard" --env "TIPTOP_STEPS=wait:2500 return says:Leave wait:2500 key:a key:shift,down key:$1,down says:$3 wait:500 key:a key:return key:shift,up key:$1,up key:shift,down key:return,down says:$3 key:esc,down wait:1000 key:esc,again key:esc,up press:No press:Don’t_allow wait:1000 key:return,again key:return,up key:shift,up key:a says:Leave" "$app" --args -homeIsList 0
    if [ "$(tr '\n' ',' < "$heard")" = "4 down,4 up,225 down,$usage down,all up,4 down,4 up," ] && ! grep -q '^never said' "$out"; then echo "ok     keys behind a $2"
    else echo "FAILED keys behind a $2:"; cat "$out" "$heard"; result=1; fi
done
# Shift pressed and let go for a question means nothing afterwards: its next press is the computer's again.
heard=$folder/heardshift; out=$folder/keysshift
open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_ACCOUNT=devices --env "TIPTOP_HEARD=$heard" --env "TIPTOP_STEPS=wait:2500 return says:Leave wait:2500 key:p,down says:Is_this_new wait:500 key:p,up key:shift press:No wait:1000 key:shift says:Leave" "$app" --args -homeIsList 0
if [ "$(tr '\n' ',' < "$heard")" = "19 down,all up,225 down,225 up," ] && ! grep -q '^never said' "$out"; then echo "ok     shift after a page"
else echo "FAILED shift after a page:"; cat "$out" "$heard"; result=1; fi
# VoiceOver finds the neighbours of the one in front, but not while that one opens or is open, and nothing of an open computer behind a page.
out=$folder/neighbours
open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_COMPUTERS=8 --env "TIPTOP_STEPS=wait:2500 arrow:right,1 wait:800 says return says:Touch_ID_to_open wait:2500 says:Leave press:Leave wait:1500 says" "$app" --args -homeIsList 0
found=$(grep '^says' "$out" | sed "$bare" | awk '{ printf "%s,", /MacBook Pro/ ? "yes" : "no" }')
if [ "$found" = "yes,no,no,yes," ]; then echo "ok     neighbours for VoiceOver"; else echo "FAILED neighbours for VoiceOver: $found"; cat "$out"; result=1; fi
# A page or a card covers the strip at the top of the window too: a click there doesn't reach "Leave" behind it. Once it is gone, the same click does.
for ask in "p request Is_this_new" "o pairing open_this_Mac"; do
    set -- $ask; out=$folder/strip$1
    open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_ACCOUNT=devices --env "TIPTOP_HEARD=$folder/heard" --env "TIPTOP_STEPS=wait:2500 size:1000,700 return says:Leave wait:2500 key:$1 says:$3 wait:1000 click:965,20 wait:1500 open press:No press:Don’t_allow wait:1500 open click:965,20 wait:1500 open" "$app" --args -homeIsList 0
    if [ "$(grep '^open' "$out" | sed 's/^open nothing$/closed/;s/^open .*/open/' | tr '\n' ',')" = "open,open,closed," ] && ! grep -q '^never said' "$out"; then echo "ok     a click at the top behind a $2"
    else echo "FAILED a click at the top behind a $2:"; cat "$out"; result=1; fi
done
exit $result
