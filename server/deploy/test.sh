#!/bin/bash
# Tests the scripts in this folder with stand-ins for Docker and the network, so that everything that can go wrong does. Needs Linux and
# root, and touches nothing outside a temporary folder. What Docker really does is tested in ci.yml. From a Mac:
#   docker run --rm -v "$PWD/server/deploy:/deploy:ro" ubuntu:22.04 bash -c "apt-get -qq update; apt-get -qq install sqlite3 > /dev/null; /deploy/test.sh"
# shellcheck disable=SC2016,SC2086,SC2329 # Text for the stand-ins, and functions that "is" calls.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
all=$(mktemp -d)
trap 'rm -rf "$all"' EXIT
chmod 755 "$all"
wrong=0
images=ghcr.io/biskremmuhammad/tiptop-server
A=sha256:$(printf 'a%.0s' {1..64}) B=sha256:$(printf 'b%.0s' {1..64}) C=sha256:$(printf 'c%.0s' {1..64})

is() { # is <what should be true> <command that says so>
    if "${@:2}"; then echo "  ok     $1"; else echo "  WRONG  $1"; wrong=1; fi
}
isnt() { is "$1" not "${@:2}"; }
not() { ! "$@"; }

# A machine as it is on a normal day: version A runs and works, main has B, and everything answers.
machine() {
    echo "$1"
    M=$(mktemp -d "$all/machine.XXXX") && chmod 755 "$M"
    export M PATH="$M/bin:$BASE" WORLD=$M/world
    mkdir -p "$M"/{bin,backups,docker,world/{data,tags}}
    cp "$here"/tiptop-{update,verify,backup,restore} "$here/verifier.Dockerfile" "$M"
    chmod 700 "$M/backups"
    sqlite3 "$WORLD/data/tiptop.db" "CREATE TABLE accounts (name TEXT); INSERT INTO accounts VALUES ('from the server')"
    echo unfinished > "$WORLD/data/tiptop.db-wal"
    chown -R 65532:65532 "$WORLD/data"
    echo "$A" > "$WORLD/running" && echo "$A" > "$WORLD/tags/tiptop-server:current"
    echo 'points to B' > "$WORLD/main"
    makes 'sqlite3 "$1" "CREATE TABLE accounts (name TEXT); INSERT INTO accounts VALUES (\"a copy\")"'
    proves "$B" 7
    echo 5 > "$M/run"
    stand_in docker '
        echo "$*" >> "$WORLD/log"
        id() { case $1 in *@*) echo "${1#*@}";; sha256:*) echo "$1";; *) cat "$WORLD/tags/$1";; esac; }
        case "$*" in
            run*verify-attestation*) cat "$WORLD/proof";;
            run*--backup*) bash "$WORLD/backup" "$(grep -oP "\S+(?=:/incoming)" <<< "$*")/copy.db";;
            manifest*) cat "$WORLD/main";;
            pull*) ;;
            "image inspect"*) id "${@: -1}";;
            "image prune"*|logs*) ;;
            inspect*) cat "$WORLD/running" 2> /dev/null;;
            tag*) new=$(id "$2") && echo "$new" > "$WORLD/tags/$3";;
            "volume inspect"*) echo "$WORLD/data"; [ ! -e "$WORLD/no-volume" ];;
            stop*) touch "$WORLD/stopped";;
            start*) rm -f "$WORLD/stopped";;
            compose*) id "$IMAGE" > "$WORLD/running"; rm -f "$WORLD/stopped";;
            *) echo "Nobody told the stand-in about: $*" >&2; exit 1;;
        esac'
    stand_in curl '[ ! -e "$WORLD/stopped" ] && ! grep -qxf "$WORLD/running" "$WORLD/broken" 2> /dev/null'
    stand_in sleep ''
}
notes() { for file in note note-weeks; do install -m 600 -o 65532 -g 65532 <(echo sums) "$WORLD/data/tiptop.$file.json"; done; }
stand_in() { printf '#!/bin/bash\n%s\n' "$2" > "$M/bin/$1"; chmod 755 "$M/bin/$1"; }
makes() { echo "$1" > "$WORLD/backup"; } # What the container that makes the copy does. $1 there is the file.
# What cosign prints: one line for each statement that is right. Here for a digest and any number of runs.
proves() {
    for run in "${@:2}"; do
        printf '{"payload":"%s","payloadType":"application/vnd.in-toto+json","signatures":[{"sig":"x"}]}\n' "$(base64 -w 0 << END
{"_type":"https://in-toto.io/Statement/v1","subject":[{"name":"$images","digest":{"sha256":"${1#*:}"}}],"predicateType":"https://slsa.dev/provenance/v1","predicate":{"buildDefinition":{"resolvedDependencies":[{"uri":"git+https://github.com/BiskremMuhammad/tiptop-remote@refs/heads/main","digest":{"gitCommit":"a879c72cfbfbeffcf6b567c93a1e46b5fc99455d"}}]},"runDetails":{"metadata":{"invocationId":"https://github.com/BiskremMuhammad/tiptop-remote/actions/runs/$run/attempts/1"}}}}
END
)"
    done > "$WORLD/proof"
}
run() { timeout 20 "$M/$1" "${@:2}" > "$M/said" 2>&1; status=$?; }
works() { [ $status -eq 0 ]; }
runs() { [ "$(cat "$WORLD/running")" = "$1" ] && [ ! -e "$WORLD/stopped" ]; }
asked() { grep -q -e "$1" "$WORLD/log" 2> /dev/null; }
said() { grep -q -e "$1" "$M/said"; }
holds() { [ "$(sqlite3 "$1" 'SELECT name FROM accounts' 2>&1)" = "$2" ]; }
nothing_in() { [ -z "$(ls -A "$1")" ]; }
no_leftovers() { ! ls -d "$M"/copying.* > /dev/null 2>&1; }
BASE=$PATH

machine 'A copy'
run tiptop-backup by-hand
is 'is made' works
is 'holds the data' holds "$M/backups/by-hand.db" 'a copy'
is 'belongs to root alone' [ "$(stat -c '%U:%G %a' "$M/backups/by-hand.db")" = 'root:root 600' ]
is 'leaves nothing else' no_leftovers
is 'is made without a network, by a user without rights' asked '--network none .*--cap-drop ALL .*--user 65532:65532'

# Something of root's that would even pass as a database, if anyone followed a link to it.
secret() { sqlite3 "$WORLD/secret.db" "CREATE TABLE accounts (name TEXT); INSERT INTO accounts VALUES ('secret')"; chmod 600 "$WORLD/secret.db"; }
for what in 'ln -s "$WORLD/secret.db" "$1"' 'mkfifo "$1"' 'mkdir "$1"' 'echo rubbish > "$1"' ': > "$1"' 'exit 1' ':'; do
    machine "Instead of a copy: $what"
    secret
    makes "$what"
    run tiptop-backup by-hand
    isnt 'is refused' works
    is 'at once' [ $status -ne 124 ]
    is 'and nothing is kept' nothing_in "$M/backups"
    is 'nor left' no_leftovers
done

for what in 'ln -s "$WORLD/secret.db"' mkfifo; do
    machine "Swapped just before it is read: $what"
    secret
    stand_in dd 'file=${1#if=}; rm "$file"; '"$what"' "$file"; PATH=${PATH#*:} exec dd "$@"'
    run tiptop-backup by-hand
    isnt 'is refused' works
    is 'at once' [ $status -ne 124 ]
    is 'and nothing is kept' nothing_in "$M/backups"
done

machine 'A link where the copy should go'
mkdir "$WORLD/elsewhere" && ln -s "$WORLD/elsewhere" "$M/backups/by-hand.db"
run tiptop-backup by-hand
is 'is replaced' holds "$M/backups/by-hand.db" 'a copy'
is 'and not followed' nothing_in "$WORLD/elsewhere"

machine 'Old copies, when no new one can be made'
makes 'exit 1'
mkdir "$M/backups/as-is" && touch "$M/backups/as-is/tiptop.db"
for name in as-is old.db new.db; do touch "$M/backups/$name"; done
touch -d '13 days ago 1 hour ago' "$M/backups/as-is" "$M/backups/old.db"
touch -d '13 days ago 1 hour' "$M/backups/new.db"
run tiptop-backup
isnt 'fails' works
is 'they go before they are two weeks old, and no sooner' [ "$(ls "$M/backups")" = new.db ]

machine 'A new version'
run tiptop-update
is 'is installed' works
is 'and runs' runs "$B"
is 'was asked for by what was proven, not by its name' asked "^pull -q $images@$B\$"
is 'has a copy from before' holds "$M/backups/before-update.db" 'a copy'
is 'only counts if ci.yml made it on main' asked "--certificate-identity https://github.com/BiskremMuhammad/tiptop-remote/.github/workflows/ci.yml@refs/heads/main $images:main\$"
is 'is checked by an exact verifier' asked 'ghcr.io/sigstore/cosign/cosign:v[0-9.]*@sha256:[0-9a-f]* verify-attestation'
rm "$WORLD/log"
run tiptop-update
is 'is not looked at again' works
isnt 'as long as main stays' asked verify-attestation

for what in 'nothing' 'rubbish' '{"payload":"e30="}'; do
    machine "A new version whose proof is: $what"
    echo "$what" > "$WORLD/proof"
    run tiptop-update
    isnt 'fails for all to see' works
    is 'and says why' said "Can't prove"
    is 'the old one stays' runs "$A"
    isnt 'and it is not even fetched' asked '^pull'
    proves "$B" 7
    run tiptop-update
    is 'it is tried again' runs "$B"
done

machine 'A registry that does not answer'
rm "$WORLD/main"
run tiptop-update
isnt 'fails for all to see' works
is 'the old one stays' runs "$A"

machine 'An older run'
proves "$B" 4 3
run tiptop-update
isnt 'fails for all to see' works
is 'the newer one stays' runs "$A"
proves "$B" 3 6 4
run tiptop-update
is 'going back on purpose works, because that is a new run' runs "$B"
is 'and counts from there' [ "$(cat "$M/run")" = 6 ]

machine 'A count that a power cut left empty'
: > "$M/run"
run tiptop-update
is 'keeps no update away' runs "$B"

machine 'A version that does not work'
echo "$B" > "$WORLD/broken"
run tiptop-update
isnt 'fails for all to see' works
is 'the old one is back' runs "$A"
rm "$WORLD/log"
run tiptop-update
is 'is not tried again' works
isnt 'nor stopped for it' asked compose
is 'the count of runs stays' [ "$(cat "$M/run")" = 5 ]

machine 'A server that keeps crashing and a database that cannot be copied'
notes
echo "$A" > "$WORLD/broken"
makes 'exit 1'
run tiptop-update
is 'the new version gets in' works
is 'and runs' runs "$B"
is 'the files are kept as they were' [ "$(ls "$M/backups/before-update-as-is")" = $'tiptop.db\ntiptop.db-wal' ]
is 'taken while the server was stopped' asked '^stop tiptop-server$'
is 'without the sums of the weekly notes' [ "$(find "$M/backups" -name '*note*')" = '' ]
is 'which go on' [ "$(cat "$WORLD/data/tiptop.note.json")" = sums ]
run tiptop-restore before-update-as-is
is 'and they can be put back' works
is 'with what they held' holds "$WORLD/data/tiptop.db" 'from the server'

machine 'When nothing at all can be kept'
makes 'exit 1'
touch "$WORLD/no-volume"
run tiptop-update
isnt 'fails for all to see' works
is 'the old one goes on' runs "$A"

machine 'Going back to a copy'
run tiptop-update
rm -f "$WORLD/log"
run tiptop-restore before-update tiptop-server:previous
is 'works' works
is 'nothing newer is next to it' [ "$(ls "$WORLD/data")" = tiptop.db ]
isnt 'nor is an update kept away' [ -e "$M/restoring" ]
is 'nothing else is left' no_leftovers
is 'the copy is in place' holds "$WORLD/data/tiptop.db" 'a copy'
is 'and belongs to the server' [ "$(stat -c '%u:%g %a' "$WORLD/data/tiptop.db")" = '65532:65532 600' ]
is 'with the version from then' runs "$A"
is 'the server was stopped first' [ "$(grep -m 1 -o -e ^stop -e ^compose "$WORLD/log")" = stop ]
is 'what was there is kept' holds "$(echo "$M"/backups/set-aside-*/tiptop.db)" 'from the server'
rm "$WORLD/log"
secret && ln -s "$WORLD/secret.db" "$M/backups/link.db"
for name in nonsense link; do
    run tiptop-restore $name
    isnt "a copy that is not there is refused, or is only a link: $name" works
    isnt 'before anything is stopped' asked ^stop
done

machine 'Going back after an update that failed'
echo "$C" > "$WORLD/tags/first" && echo "$A" > "$WORLD/tags/second"
run tiptop-update first && run tiptop-update second
is 'the one before is known' [ "$(cat "$WORLD/tags/tiptop-server:previous")" = "$C" ]
echo "$B" > "$WORLD/broken"
run tiptop-update
isnt 'the third fails' works
is 'and changes nothing about that' [ "$(cat "$WORLD/tags/tiptop-server:previous")" = "$C" ]
echo "$B" > "$WORLD/tags/third"
run tiptop-update third
is 'asked for by hand, it says that it was refused' said "tried before and didn't work"
is 'and the second goes on' runs "$A"
run tiptop-update second
is 'asked for the one that runs, it says so' said 'second already runs'
run tiptop-update tiptop-server:previous
is 'going back works' works
is 'and the first runs' runs "$C"

machine 'A disk that is full'
echo "$C" > "$WORLD/tags/tiptop-server:previous"
makes 'exit 1'
stand_in cp 'exit 1'
run tiptop-update
isnt 'stops the update' works
is 'the old one goes on' runs "$A"
is 'and the one before is still known' [ "$(cat "$WORLD/tags/tiptop-server:previous")" = "$C" ]
sqlite3 "$M/backups/good.db" 'CREATE TABLE accounts (name TEXT)'
run tiptop-restore good
isnt 'stops a restore' works
is 'the old one goes on after that too' runs "$A"
is 'with its database' holds "$WORLD/data/tiptop.db" 'from the server'
isnt 'and updates are not kept away' [ -e "$M/restoring" ]

for what in 'echo rubbish >' ': >' 'mkdir' 'f() { sqlite3 "$1" "CREATE TABLE other (name TEXT)"; }; f'; do
    machine "Put back something that is not our database: $what"
    eval "$what \"$M/backups/bad.db\""
    run tiptop-restore bad
    isnt 'fails for all to see' works
    is 'and says why' said 'damaged or not our database'
    isnt 'before anything is stopped' asked ^stop
    is 'the database is as it was' holds "$WORLD/data/tiptop.db" 'from the server'
    is 'nothing is left' no_leftovers
done

machine 'Two restores right after each other'
notes
for name in one two; do sqlite3 "$M/backups/$name.db" "CREATE TABLE accounts (name TEXT); INSERT INTO accounts VALUES ('$name')"; done
run tiptop-restore one && run tiptop-restore two
is 'each keeps what was there' [ "$(for set in "$M"/backups/set-aside-*; do sqlite3 "$set/tiptop.db" 'SELECT name FROM accounts'; done)" = $'from the server\none' ]
is 'without the sums of the weekly notes' [ "$(find "$M/backups" -name '*note*')" = '' ]
is 'which go on' [ "$(cat "$WORLD/data/tiptop.note.json" "$WORLD/data/tiptop.note-weeks.json")" = $'sums\nsums' ]

machine 'A copy the server does not work with'
sqlite3 "$M/backups/newer.db" 'CREATE TABLE accounts (name TEXT)'
echo "$A" > "$WORLD/broken"
run tiptop-restore newer
isnt 'fails for all to see' works
is 'and names what was there' said "tiptop-restore $(cd "$M/backups" && ls -d set-aside-*)\$"
rm "$WORLD/broken"
run tiptop-restore "$(cd "$M/backups" && ls -d set-aside-*)"
is 'which can be put back' holds "$WORLD/data/tiptop.db" 'from the server'

machine 'A restore that is cut off when the old database is gone'
sqlite3 "$M/backups/good.db" "CREATE TABLE accounts (name TEXT); INSERT INTO accounts VALUES ('good')"
stand_in mv 'kill -9 $PPID'
run tiptop-restore good
isnt 'has no database' [ -e "$WORLD/data/tiptop.db" ]
rm "$M/bin/mv" "$WORLD/log"
for image in '' tiptop-server:current; do
    run tiptop-update $image
    isnt 'no update goes on from there' works
    is 'it says why' said 'cut off while it put backups/good.db in place'
    isnt 'and nothing is started' asked '^compose\|^start'
done
stand_in cp 'exit 1'
run tiptop-restore good
isnt 'when the next try fails too' works
is 'the server stays off' [ -e "$WORLD/stopped" ]
is 'and updates still know' [ -e "$M/restoring" ]
rm "$M/bin/cp"
run tiptop-restore good
is 'run again, it works' works
is 'and the copy is in place' holds "$WORLD/data/tiptop.db" good
run tiptop-update
is 'then updates go on' runs "$B"

[ $wrong = 0 ] && echo 'All as it should be.'
exit $wrong
