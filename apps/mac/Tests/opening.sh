#!/bin/sh
# make test-opening: the computer that was pressed is the one that opens, in the list and in the carousel.
# $1: the finished debug app. It presses its own window, behind all others, and prints what the window says.
set -eu
app=$1; folder=$(mktemp -d); result=0; count=0

# $1: what it proves. $2: 1 for the list. $3: the steps. $4: the computers it may be. The first "says" is the question, the second the open computer.
try() {
    count=$((count + 1)); out=$folder/$count
    open -g -n -W --stdout "$out" --env TIPTOP_DEMO=1 --env TIPTOP_COMPUTERS=8 --env "TIPTOP_STEPS=wait:2500 $3" "$app" --args -homeIsList "$2"
    asked=$(sed -n 's/.*Touch ID to open \([^|]*[^| ]\).*/\1/p' "$out" | head -1)
    opened=$(grep '^says' "$out" | tail -1)
    for name in $4; do
        name=$(echo "$name" | tr _ ' ')
        [ "$asked" = "$name" ] && case "$opened" in "says $name |"*) echo "ok     $1: $name"; return;; esac
    done
    echo "FAILED $1: asked for \"$asked\", then $opened"; result=1
}

both="MacBook_Air MacBook_Pro"; then="wait:700 says wait:4500 says"
try "two rows at the same moment" 1 "press:MacBook_Air,MacBook_Pro $then" "$both"
try "and the other way round" 1 "press:MacBook_Pro,MacBook_Air $then" "$both"
exit $result
