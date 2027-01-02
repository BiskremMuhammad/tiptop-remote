#!/bin/bash
# Tests tiptop-count in a temporary folder, with a stand-in for tiptop-backup. Needs Linux and root. From a Mac, as test.sh.
# shellcheck disable=SC2016 # Text for eval.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
M=$(mktemp -d)
trap 'rm -rf "$M"' EXIT
chmod 755 "$M"
cp "$here/tiptop-count" "$M"
touch -d '30 days ago' "$M/tiptop-count"
mkdir -m 700 "$M/backups"
wrong=0
today=$M/backups/tiptop-$(date +%F).db yesterday=$M/backups/tiptop-$(date -d yesterday +%F).db
is() { if [ "$2" = "$3" ]; then echo "  ok     $1"; else echo "  WRONG  $1: $2"; wrong=1; fi; }
run() { timeout 20 "$M/tiptop-count" "$@" > "$M/said" 2>&1; status=$?; }
says() { cat "$M/totals/night.json" 2> /dev/null; }
part() { says | grep -oP "\"$1\":\K(\{[^}]*\}|[^,}]*)" | head -1; }
clean() { find "$M" -maxdepth 1 -name 'copying.*' | wc -l; }
# copy <file> <accounts> <made hours ago> <hours ago:kind of device> ...: account n has the nth device on its list, and the rest have one that was never online since.
copy() {
    local file=$1 many=$2 ago=$3 n=0 sql at
    shift 3
    at=$(($(date +%s) - ago * 3600))
    rm -f "$file"
    sql="CREATE TABLE accounts (id BLOB PRIMARY KEY, subject TEXT NOT NULL) STRICT; CREATE TABLE members (account BLOB NOT NULL, device BLOB NOT NULL, PRIMARY KEY (account, device)) STRICT;
        CREATE TABLE devices (id BLOB PRIMARY KEY, account BLOB NOT NULL, platform TEXT NOT NULL, seen INTEGER NOT NULL) STRICT; CREATE TABLE entries (account BLOB NOT NULL, sequence INTEGER NOT NULL, body BLOB NOT NULL, PRIMARY KEY (account, sequence)) STRICT;
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < $many) INSERT INTO accounts SELECT CAST('secret' || i AS BLOB), 'secret' || i FROM n;
        INSERT INTO members SELECT id, x'ff' || rowid FROM accounts;"
    sql=${sql//x\'ff\' || rowid/CAST(\'device\' || rowid AS BLOB)}
    for one; do n=$((n + 1)) sql+="INSERT INTO devices VALUES (CAST('device$n' AS BLOB), CAST('secret$n' AS BLOB), '${one#*:}', ($at - ${one%:*} * 3600) * 1000);"; done
    sqlite3 "$file" "$sql"
    chmod 600 "$file"
    touch -d "@$at" "$file"
}

echo 'A normal night'
copy "$yesterday" 6 24
copy "$today" 23 0 1:mac 2:mac 3:mac 4:mac 5:mac 23:ios 30:ios 400:android 800:windows
sqlite3 "$today" "INSERT INTO accounts VALUES (x'aa', 'secret-nothing yet'); INSERT INTO devices VALUES (x'bb', x'aa', 'windows', 99999999999999), (x'cc', CAST('secret1' AS BLOB), 'android', 99999999999999)"
touch -d "@$(date +%s)" "$today"
run
is 'works' "$status $(cat "$M/said")" '0 '
is 'every account with a list' "$(part accounts)" 23
is 'new since the night before' "$(part new)" 17
is 'online that day, and only what is on a list' "$(part people) $(part kinds)" '6 {"mac":5,"iphone":1,"android":0,"windows":0}'
is 'online in 30 days' "$(part people30) $(part kinds30)" '8 {"mac":5,"iphone":2,"android":1,"windows":0}'
is 'has the day and nothing else' "$(says | grep -oP '"\w+"(?=:)' | sort -u | tr -d '\n')" '"accounts""android""at""day""iphone""kinds""kinds30""mac""new""people""people30""windows"'
is 'can be read by the page, and not changed' "$(stat -c '%U %a' "$M/totals/night.json")" 'root 644'
is 'the copy stays root'\''s alone' "$(stat -c '%U:%G %a' "$today")" 'root:root 600'
is 'leaves nothing else' "$(clean) $(cd "$M/totals" && echo *)" '0 night.json week.json'
is 'no id anywhere' "$(grep -rl secret "$M/totals" "$M/said")" ''

echo 'New'
copy "$yesterday" 23 21; run; is 'nobody is 0' "$(part new)" 0
copy "$yesterday" 30 27; run; is 'some who left are 0 too' "$(part new)" 0
for hours in 18 29 50; do copy "$yesterday" 6 $hours; run; is "a copy from $hours hours before is no day: unknown, not 0" "$status $(part new)" '0 null'; done
rm "$yesterday"; run; is 'no copy from the night before: unknown, not 0' "$status $(part new)" '0 null'

echo 'Nothing from before this was put here'
copy "$yesterday" 6 24
touch -d '2 hours ago' "$M/tiptop-count"; run
is 'the night before doesn'\''t count' "$status $(part new)" '0 null'
before=$(says); touch -d 'next hour' "$M/tiptop-count"; run
is 'nor does tonight' "$([ $status -ne 0 ] && says)" "$before"
touch -d '30 days ago' "$M/tiptop-count"

for what in 'rm "$today"' 'echo rubbish > "$today"' ': > "$today"' 'rm "$today"; ln -s "$M/other.db" "$today"' 'sqlite3 "$today" "DROP TABLE devices"' 'copy "$today" 30 0; echo rubbish > "$yesterday"; touch -d yesterday "$yesterday"'; do
    echo "When it goes wrong: $what"
    rm -f "$yesterday"; copy "$M/other.db" 50 0; copy "$today" 8 0; run
    before=$(says)
    eval "$what"
    run
    is 'it fails for all to see' "$([ $status -ne 0 ] && [ $status -ne 124 ] && echo yes)" yes
    is 'and the numbers from before stay' "$(says)" "$before"
    is 'and nothing is left' "$(clean)" 0
done

echo 'Once a week'
rm "$yesterday"
week() { cat "$M/totals/week.json" 2> /dev/null; }
# joined <how many> <days ago they joined> <kind:days ago online> ...: each of them has all these devices.
people=0
joined() {
    local many=$1 days=$2 i n one sql=''
    shift 2
    for ((i = 0; i < many; i++)); do
        people=$((people + 1)) n=0
        sql+="INSERT INTO accounts VALUES (CAST('secret-w$people' AS BLOB), 'secret-w$people');
            INSERT INTO entries VALUES (CAST('secret-w$people' AS BLOB), 0, CAST('{\"version\":1,\"time\":' || (($now - $days * 86400 - 3600) * 1000) || ',\"action\":\"start\"}' AS BLOB));
            INSERT INTO entries VALUES (CAST('secret-w$people' AS BLOB), 1, CAST('{\"time\":$((now * 1000))}' AS BLOB));"
        for one; do n=$((n + 1)) sql+="INSERT INTO members VALUES (CAST('secret-w$people' AS BLOB), CAST('w$people-$n' AS BLOB));
            INSERT INTO devices VALUES (CAST('w$people-$n' AS BLOB), CAST('secret-w$people' AS BLOB), '${one%:*}', ($now - ${one#*:} * 86400) * 1000);"; done
    done
    sqlite3 "$today" "$sql"
}
fresh() { copy "$today" 0 0; now=$(stat -c %Y "$today"); rm -f "$M/totals/week.json"; }
counted() { touch -d "@$now" "$today"; run; week | grep -oP '"week".*(?=})'; }
fresh; joined 4 8 mac:1 ios:1
is 'four people are too few' "$(counted)" '"week":null,"month":null'
fresh; joined 6 7 mac:1 ios:1; joined 5 13 windows:1; joined 9 6 mac:1 ios:1; joined 9 14 mac:1 ios:1
is 'who joined 7 to 13 days ago, and nobody else' "$(counted)" '"week":{"weeks":1,"people":11,"two":6,"online":11,"phone":6},"month":null'
fresh; joined 5 30 mac:1 ios:9; joined 6 36 ios:1 android:9; joined 9 29 mac:1; joined 9 37 mac:1
is 'and 30 to 36 days ago; two phones are no computer' "$(counted | grep -o '"month.*')" '"month":{"weeks":1,"people":11,"two":5,"online":11,"phone":6}'
fresh; joined 2 8 mac:1; joined 2 15 mac:9; joined 1 22 ios:1; joined 9 29 mac:1
is 'too few in one week: up to four together, and no more than it needs' "$(counted | grep -o '.*"month')" '"week":{"weeks":3,"people":5,"two":0,"online":"some","phone":"some"},"month'
fresh; joined 1 8 mac:1; joined 8 9 mac:9 ios:9
is '1 who was online is a few, 1 who doesn'\''t have two is all but a few' "$(counted)" '"week":{"weeks":1,"people":9,"two":"all but a few","online":"a few","phone":0},"month":null'
fresh; joined 4 8 mac:9; joined 5 9 mac:1
is 'from five on it is exact, if it isn'\''t nearly all' "$(counted | grep -oP '"online":\K[^,]*')" '"all but a few"'
fresh; joined 5 8 mac:9; joined 5 9 mac:1
is 'five of ten' "$(counted | grep -oP '"online":\K[^,]*')" 5
fresh; joined 5 8 mac:1; sqlite3 "$today" "UPDATE entries SET body = x'ff00' WHERE sequence = 0 AND account = (SELECT min(account) FROM entries); INSERT INTO devices VALUES (x'dd', (SELECT min(account) FROM entries), 'ios', 99999999999999)"
is 'a start that can'\''t be read isn'\''t counted' "$(counted)" '"week":null,"month":null'
is 'it has sums and nothing else' "$(week | grep -oP '"\w+"(?=:)' | sort -u | tr -d '\n')$(grep -rl secret "$M/totals" "$M/said")" '"at""day""month""week"'
is 'can be read by the page, and not changed' "$(stat -c '%U %a' "$M/totals/week.json")" 'root 644'
fresh; joined 5 8 mac:1; counted > "$M/first"; before=$(week); joined 5 9 mac:1; touch -d '6 days ago' "$M/totals/week.json"; counted > /dev/null
is 'six days later nothing is counted again' "$(week)" "$before"
touch -d '7 days ago' "$M/totals/week.json"
is 'after seven it is' "$(counted | grep -oP '"people":\K\d+')" 10
touch -d '8 days ago' "$M/totals/week.json"; before=$(week); sqlite3 "$today" 'DROP TABLE entries'; counted > /dev/null
is 'when it goes wrong, it fails for all to see, and the ones from before stay' "$([ $status -ne 0 ] && week)$(clean)" "${before}0"
rm -f "$M/totals/week.json"

echo 'Today so far'
# A day has to have begun for this, whatever the time is now.
mkdir "$M/bin"
cat > "$M/bin/date" <<'D'
#!/bin/bash
[ "$*" != +%-H ] || { cat "$HOUR"; exit; }
[ "$*" != '-d today 00:00 +%s' ] || { echo $(($(/usr/bin/date +%s) - 9 * 3600)); exit; }
exec /usr/bin/date "$@"
D
chmod 755 "$M/bin/date"
export PATH="$M/bin:$PATH" HOUR=$M/hour
echo 9 > "$HOUR"
says() { cat "$M/totals/now.json" 2> /dev/null; }
copy "$M/now.db" 9 0 1:mac 8:windows 10:android
copy "$today" 7 5; rm -f "$yesterday"
printf '#!/bin/bash\n[ "$1" = counting ] && cp "%s" "%s/backups/counting.db"\n' "$M/now.db" "$M" > "$M/tiptop-backup"
chmod 755 "$M/tiptop-backup"
night=$(cat "$M/totals/night.json")
run today
is 'works' "$status $(cat "$M/said")" '0 '
is 'since midnight, and new since the night'\''s copy' "$(part accounts) $(part new) $(part people) $(part kinds)" '9 2 2 {"mac":1,"iphone":0,"android":0,"windows":1}'
is 'nothing about 30 days' "$(says | grep -c 30\")" 0
is 'says when it ends' "$(part until)" "$(date -d 'tomorrow 00:00' +%s)"
is 'its copy is gone at once' "$(ls "$M/backups")" "$(basename "$today")"
is 'the night'\''s numbers stay' "$(cat "$M/totals/night.json")" "$night"
before=$(says)
printf '#!/bin/bash\necho rubbish > "%s/backups/counting.db"\n' "$M" > "$M/tiptop-backup"; run today
is 'a damaged copy fails, and is gone too' "$([ $status -ne 0 ] && says)$(ls "$M/backups")" "$before$(basename "$today")"
printf '#!/bin/bash\nexit 1\n' > "$M/tiptop-backup"; run today
is 'no copy fails' "$([ $status -ne 0 ] && says)" "$before"
touch -d yesterday "$M/totals/now.json"; run today
is 'yesterday'\''s goes, also when counting fails' "$(ls "$M/totals")" night.json
echo 0 > "$HOUR"; echo old > "$M/totals/now.json"; touch -d yesterday "$M/totals/now.json"; : > "$M/backups/counting.db"; run today
is 'at midnight it only clears away' "$status$(ls "$M/totals")$(ls "$M/backups")" "0night.json$(basename "$today")"

[ $wrong = 0 ] && echo 'All as it should be.'
exit $wrong
