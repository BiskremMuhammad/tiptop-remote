#!/bin/bash
# Tests tiptop-notes in a temporary folder, with a stand-in for Docker. Needs Linux and root. From a Mac, as test.sh.
# shellcheck disable=SC2016,SC2034,SC2012 # Text for eval, and what it uses. Our own file names.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
M=$(mktemp -d)
trap 'rm -rf "$M"' EXIT
cp "$here/tiptop-notes" "$M"
mkdir -p "$M"/{bin,data,backups}
printf '#!/bin/bash\n[ "$*" = "volume inspect -f {{.Mountpoint}} tiptop_data" ] && echo "%s/data"\n' "$M" > "$M/bin/docker"
chmod 755 "$M/bin/docker"
export PATH="$M/bin:$PATH"
wrong=0 weeks=$M/data/tiptop.note-weeks.json
is() { if [ "$2" = "$3" ]; then echo "  ok     $1"; else echo "  WRONG  $1: $2"; wrong=1; fi; }
run() { timeout 20 "$M/tiptop-notes" > "$M/said" 2>&1; status=$?; }
there() { (cd "$M/totals" && find . -name 'note-*' -printf '%f\n' | sort | tr '\n' ' '); }
left() { find "$M" -maxdepth 1 -name 'copying.*' | wc -l; }
monday() { date -u -d "$(date -u -d "-$(($(date -u +%u) - 1)) days" +%F) -$1 weeks" +%F; } # monday <how many weeks ago>
names=$(sed -n "/^sums='/,/^'/p" "$M/tiptop-notes" | grep -v "'")
one=1 # What each note adds to every sum.
group() { # group <name> <notes>
    local sum text='' left=3
    [ "$1" != all ] || left=999
    for sum in $names; do [ $((left--)) -gt 0 ] || break; text+=",\"$sum\":$(($2 * one))"; done
    printf ',"%s":{%s}' "$1" "${text#,}"
}
week() { # week <monday> <kind of device, or all> <notes> ...
    local line="{\"week\":\"$1\""
    shift
    while [ $# -gt 0 ]; do line+=$(group "$1" "$2"); shift 2; done
    echo "$line}"
}
two=$(monday 2) three=$(monday 3)

echo 'No week yet'
run; is 'is nothing wrong' "$status $(cat "$M/said")$(there)" '0 '

echo 'Two finished weeks'
{ week "$three" all 12; week "$two" all 41 mac 11 ios 10 others 20; } > "$weeks"
run
is 'works' "$status $(cat "$M/said")" '0 '
is 'each has a file' "$(there)" "note-$three.json note-$two.json "
is 'with the same sums, and a word whether they can be right' "$(sed 's/,"doubt":null//' "$M/totals/note-$two.json")" "$(tail -1 "$weeks")"
is 'can be read by the page, and not changed' "$(stat -c '%U %a' "$M/totals/note-$two.json")" 'root 644'
is 'leaves nothing else' "$(left) $(ls "$M/totals" | wc -l)" '0 2'
before=$(cat "$M/totals/note-$two.json")
week "$two" all 99 > "$weeks"; run
is 'what came first stays' "$status $(cat "$M/totals/note-$two.json")" "0 $before"

echo 'More notes than devices'
others=9
night() { echo "{\"kinds\":{\"mac\":0,\"iphone\":0,\"android\":0,\"windows\":0},\"people30\":9,\"kinds30\":{\"mac\":$1,\"iphone\":$2,\"android\":$others,\"windows\":$others}}" > "$M/totals/night.json"; }
doubt() { rm -f "$M"/totals/note-*; run; grep -oP '"doubt":\K\w+' "$M/totals/note-$two.json"; }
week "$two" all 41 mac 11 ios 13 others 17 > "$weeks"
night 11 13; is 'as many is right' "$(doubt)" false
night 11 12; is 'one more on iPhones is not' "$(doubt)" true
night 10 50; is 'nor on Macs' "$(doubt)" true
others=8
night 11 13; is 'nor more others than devices of the rest' "$(doubt)" true
week "$two" all 41 > "$weeks"
night 12 13; is 'without groups everybody counts together' "$(doubt)" false
night 12 12; is 'and one more is too many' "$(doubt)" true
touch -d '2 days ago' "$M/totals/night.json"; is 'without tonight'\''s count nobody knows' "$(doubt)" null
rm "$M/totals/night.json"

echo 'Kept for 400 days'
touch "$M/totals/note-$(date -u -d '401 days ago' +%F).json" "$M/totals/note-$(date -u -d '399 days ago' +%F).json" "$M/totals/now.json"
rm "$weeks"; run
is 'then it goes, also when there is nothing new' "$status $(there)" "0 note-$(date -u -d '399 days ago' +%F).json note-$two.json "
is 'and nothing else does' "$(ls "$M/totals/now.json")" "$M/totals/now.json"

good=$(week "$two" all 22 mac 10 ios 12)
echo secret > "$M/secret"
while IFS='|' read -r what how; do
    rm -rf "$M"/totals/note-* "$weeks"
    # A right week comes before it: nothing at all is taken.
    { week "$three" all 9; [ "${how:0:1}" = ! ] || eval "$how"; } > "$weeks"
    [ "${how:0:1}" != ! ] || eval "${how:1}"
    run
    is "Refused: $what" "$([ $status -ne 0 ] && [ $status -ne 124 ] && echo refused) $(there)$(left)" 'refused 0'
done <<'END'
a link|!ln -sf "$M/secret" "$weeks"
a link to nothing|!ln -sf "$M/nothing" "$weeks"
a pipe|!rm "$weeks"; mkfifo "$weeks"
a folder|!rm "$weeks"; mkdir "$weeks"
too large|for _ in $(seq 60); do week "$two" all 22 mac 10 ios 12; done
rubbish|echo rubbish
an empty line|echo
half a line|echo "${good:0:300}"
something after it|echo "$good,"
a field more|echo "${good/\"notes\"/\"name\":1,\"notes\"}"
a field less|echo "${good/\"lost\":22,/}"
a word in place of a number|echo "${good/\"lost\":22/\"lost\":\"x\"}"
a zero in front|echo "${good/\"lost\":22/\"lost\":022}"
a huge number|echo "${good/\"lost\":22/\"lost\":1234567890}"
another kind|echo "${good/\"ios\"/\"linux\"}"
a kind twice|echo "${good%\}}$(group ios 12)}"
kinds in another order|week "$two" all 22 ios 12 mac 10
others in front|week "$two" all 22 others 12 mac 10
no sum of all|week "$two" mac 10 ios 12
four notes|week "$two" all 4
a group with nine|week "$two" all 19 mac 10 ios 9
one group alone|week "$two" all 12 ios 12
four that can be told from the rest|week "$two" all 26 mac 10 ios 12
more in the groups than in all|week "$two" all 21 mac 10 ios 12
openings that don't add up|echo "${good/\"opened\":22/\"opened\":21}"
a reason by kind|echo "${good%\}\}},\"failed_pin\":5}}"
minutes by kind|echo "${good%\}\}},\"minutes\":5}}"
a week that still takes notes|week "$(monday 1)" all 12
the week that runs|week "$(monday 0)" all 12
a Tuesday|week "$(date -u -d "$two 1 day" +%F)" all 12
no day at all|week 2026-02-31 all 12
a way out of the folder|week ../../secret all 12
END
[ $wrong = 0 ] && echo 'All as it should be.'
exit $wrong
