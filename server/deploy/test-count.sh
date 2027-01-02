#!/bin/bash
# Tests tiptop-count in a temporary folder. Needs Linux and root. From a Mac, as test.sh.
# shellcheck disable=SC2016 # Text for eval.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
M=$(mktemp -d)
trap 'rm -rf "$M"' EXIT
chmod 755 "$M"
cp "$here/tiptop-count" "$M"
mkdir -m 700 "$M/backups"
wrong=0
today=$M/backups/tiptop-$(date +%F).db week=$M/backups/tiptop-$(date -d '7 days ago' +%F).db
is() { if [ "$2" = "$3" ]; then echo "  ok     $1"; else echo "  WRONG  $1: $2"; wrong=1; fi; }
run() { timeout 20 "$M/tiptop-count" > "$M/said" 2>&1; status=$?; }
says() { cat "$M/totals/today.json" 2> /dev/null; }
clean() { find "$M" -maxdepth 1 -name 'copying.*' | wc -l; }
# copy <file> <accounts> <hours ago:kind of device> ...: account n has the nth device, and the rest have none.
copy() {
    local file=$1 many=$2 n=0 sql
    shift 2
    rm -f "$file"
    sql="CREATE TABLE accounts (id BLOB PRIMARY KEY, provider TEXT NOT NULL, subject TEXT NOT NULL) STRICT;
        CREATE TABLE devices (id BLOB PRIMARY KEY, account BLOB NOT NULL, platform TEXT NOT NULL, seen INTEGER NOT NULL) STRICT;
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < $many) INSERT INTO accounts SELECT CAST('secret' || i AS BLOB), 'google', 'secret' || i FROM n;"
    for one; do n=$((n + 1)) sql+="INSERT INTO devices VALUES (x'$(printf %04x $n)', CAST('secret$n' AS BLOB), '${one#*:}', ($(date +%s) - ${one%:*} * 3600) * 1000);"; done
    sqlite3 "$file" "$sql"
    chmod 600 "$file"
}
macs() { for ((i = 0; i < $1; i++)); do echo "${2:-1}:mac"; done; }

echo 'A normal night'
copy "$week" 6
# shellcheck disable=SC2046 # Many words.
copy "$today" 23 $(macs 7) 1:ios 2:ios 1:android 30:windows 200:windows
run
is 'works' "$status" 0
is 'says totals, "under 5" and rounded down' "$(says)" "{\"day\":\"$(date +%F)\",\"accounts\":20,\"people\":10,\"mac\":5,\"ios\":\"under 5\",\"android\":\"under 5\",\"windows\":0,\"linux\":0,\"new\":15}"
is 'has no sum of all devices' "$(says | grep -c devices)" 0
is 'can be read by the page, and not changed' "$(stat -c '%U %a' "$M/totals/today.json")" 'root 644'
is 'the copy stays root'\''s alone' "$(stat -c '%U:%G %a' "$today")" 'root:root 600'
is 'leaves nothing else' "$(clean)$(ls "$M/totals")" 0today.json
is 'no id anywhere' "$(grep -rl secret "$M/totals" "$M/said")" ''

echo 'The borders'
for pair in 0:0 '1:"under 5"' '4:"under 5"' 5:5 9:5 10:10; do
    copy "$today" 12 && sqlite3 "$today" "DELETE FROM accounts WHERE rowid > ${pair%%:*}"
    run
    is "${pair%%:*} is said as" "$(says | grep -oP '"accounts":\K[^,]*')" "${pair#*:}"
done

echo 'Nobody new, and some who left'
copy "$week" 9
copy "$today" 8
run
is 'is 0' "$(says | grep -oP '"new":\K[^}]*')" 0

echo 'No copy from a week ago'
rm "$week"
run
is 'is unknown, not 0' "$(says | grep -oP '"new":\K[^}]*')" null

for what in 'rm "$today"' 'echo rubbish > "$today"' ': > "$today"' 'rm "$today"; ln -s "$M/other.db" "$today"' 'sqlite3 "$today" "DROP TABLE devices"' 'copy "$today" 30; echo rubbish > "$week"'; do
    echo "When it goes wrong: $what"
    rm -f "$week"; copy "$M/other.db" 50; copy "$today" 8; run
    before=$(says)
    eval "$what"
    run
    is 'it fails for all to see' "$([ $status -ne 0 ] && [ $status -ne 124 ] && echo yes)" yes
    is 'and the numbers from before stay' "$(says)" "$before"
    is 'and nothing is left' "$(clean)" 0
done

[ $wrong = 0 ] && echo 'All as it should be.'
exit $wrong
