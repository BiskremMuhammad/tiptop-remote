#!/bin/bash
# make test-updates: a changed, foreign or older version is refused, and a good one waits until nobody is busy. By itself and by hand.
# With the app's own Updates.swift, UpdateCheck.swift, TestVersions.swift, OpenAgain.swift and Info.plist, throwaway keys, and a server on this Mac only.
# $1: Sparkle, with its bin. $2: a folder to build in.
set -euo pipefail
sparkle=$1 work=$2 here=$(cd "$(dirname "$0")" && pwd)
id=com.biskremer.tiptop.update-test
stuck=$work-stuck
rm -rf "$work" "$stuck" && mkdir -p "$work/site" && cd "$work"
server= app=
finish() {
    [ -z "$app" ] || kill "$app" 2>/dev/null || true
    [ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null || true
    chflags -R nouchg "$HOME/Library/Caches/$id" 2>/dev/null || true
    rm -rf "$work" "$HOME/Library/Caches/$id" "$HOME/Library/HTTPStorages/$id"
    defaults delete $id 2>/dev/null || true
}
trap finish EXIT
framework=$(find "$sparkle" -type d -name Sparkle.framework -path '*macos*' | head -1); [ -n "$framework" ] || framework=$sparkle/Sparkle.framework
cp "$here/updates.swift" main.swift
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14" -F "$(dirname "$framework")" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -o try "$here/../Sources/Updates.swift" "$here/../Sources/UpdateCheck.swift" "$here/../Sources/TestVersions.swift" "$here/../Sources/OpenAgain.swift" main.swift
mkdir menu && cp "$here/update-menu.swift" menu/main.swift
swiftc -swift-version 5 -D DEBUG -target "$(uname -m)-apple-macos14.4" -F "$(dirname "$framework")" -framework Sparkle \
    -o menu/try "$here/../Sources/Updates.swift" "$here/../Sources/UpdateCheck.swift" "$here/../Sources/TestVersions.swift" "$here/../Sources/OpenAgain.swift" "$here/../Sources/UpdateMenu.swift" menu/main.swift
export DYLD_FRAMEWORK_PATH=$(dirname "$framework")
menu/try 2>/dev/null || menu=1
ours=$(./try keys "$work/ours.key") theirs=$(./try keys "$work/theirs.key")
unset DYLD_FRAMEWORK_PATH
printf '#!/bin/bash\nDYLD_FRAMEWORK_PATH=%q exec ./try again "$@"\n' "$(dirname "$framework")" >leave-behind && chmod +x leave-behind

# While there is a file "half", a new version breaks off in the middle. While there is "slow", it stops there and goes on afterwards. With "broken", the list can't be had.
cat >server.py <<'PY'
import functools, http.server, os, time
class Site(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        print("FROM", self.path, self.headers["User-Agent"], self.headers["Accept-Language"], *sorted(set(self.headers) - {"User-Agent", "Accept-Language"}))
        if self.path.endswith(".xml") and os.path.exists("broken"): return self.send_error(500)
        if not self.path.endswith(".zip") or not (os.path.exists("half") or os.path.exists("slow")): return super().do_GET()
        data = open("site" + self.path, "rb").read()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data[:len(data) // 2]); self.wfile.flush(); self.close_connection = True
        if os.path.exists("half"): return
        while os.path.exists("slow"): time.sleep(0.1)
        self.wfile.write(data[len(data) // 2:])
site = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Site, directory="site"))
print("port", site.server_port); site.serve_forever()
PY
python3 -u server.py >>server.log 2>&1 & server=$!
for _ in $(seq 50); do port=$(sed -nE 's/^port ([0-9]+)$/\1/p' server.log); [ -n "$port" ] && break; sleep 0.1; done
site=http://127.0.0.1:$port

# $1: the build. $2: the folder. The Info.plist is the app's own, so what Sparkle must insist on is tested as it ships.
make_app() {
    local to="$2/Try.app/Contents"
    mkdir -p "$to/MacOS" "$to/Frameworks" && cp try "$to/MacOS/" && cp -R "$framework" "$to/Frameworks/"
    cp "$here/../Config/Info.plist" "$to/Info.plist"
    for pair in "CFBundleIdentifier=$id" CFBundleExecutable=try CFBundleName=Try CFBundleDisplayName=Try "CFBundleVersion=$1" "CFBundleShortVersionString=0.0.$1" \
        CFBundleDevelopmentRegion=en "SUFeedURL=$site/mac.xml" "SUPublicEDKey=$ours"; do plutil -replace "${pair%%=*}" -string "${pair#*=}" "$to/Info.plist"; done
    plutil -replace LSUIElement -bool true "$to/Info.plist"
    plutil -replace LSMinimumSystemVersion -string 14.0 "$to/Info.plist"
    codesign -f -s - --deep "$2/Try.app" 2>/dev/null
}
for build in 4 5 6; do make_app $build "build-$build"; done
zip_of() { ditto -c -k --sequesterRsrc --keepParent "build-$1/Try.app" "site/$2"; }
signature() { "$sparkle/bin/sign_update" --ed-key-file "$1" -p "$2"; }
# $1: the build it claims. $2: the file. $3: the file's key. $4: the list's key. $5: for which app. $6: how many bytes more the list claims.
feed() {
    cat >site/mac.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>Try</title><sparkle:bundleIdentifier>${5:-$id}</sparkle:bundleIdentifier>
<item><title>0.0.$1</title><sparkle:version>$1</sparkle:version><sparkle:shortVersionString>0.0.$1</sparkle:shortVersionString>${must:-}
<enclosure url="$site/$2" length="$(($(stat -f %z "site/$2") + ${6:-0}))" type="application/octet-stream" sparkle:edSignature="$(signature "$3" "site/$2")"/></item></channel></rss>
XML
    "$sparkle/bin/sign_update" --ed-key-file "$4" site/mac.xml >/dev/null
}
installed() { plutil -extract CFBundleVersion raw run/Try.app/Contents/Info.plist; }
# What the row says right now.
says() { [ "$(cat run/state 2>/dev/null)" = "$1" ]; }
gone() { ! kill -0 "$app" 2>/dev/null; }
# $1: how its name ends.
fetched() { grep -qE "GET /[^ ]*$1 " server.log; }
# What has to become true. A busy Mac may take its time, so the limit is only there for what never comes.
# The state of an app that is gone doesn't change any more.
until_true() { local end=$((SECONDS + 300)); until "$@"; do [ $SECONDS -lt $end ] && ! { [ "$1" = says ] && [ -n "$app" ] && gone; } || { keep "$*"; return 1; }; sleep 0.2; done; }
# What was going on, for whoever looks into it. It stays after the test, until the next one.
keep() { local to; mkdir -p "$stuck"; to="$stuck/$(ls "$stuck" | wc -l | tr -d ' ')"; mkdir "$to"; echo "$1" >"$to/waited for"; cp run/log run/state server.log site/mac.xml "$to/" 2>/dev/null || true; echo "       what was going on is in $to"; }
start() {
    until_true rm -rf run "$HOME/Library/Caches/$id"
    defaults delete $id 2>/dev/null || true
    mkdir run && cp -R build-5/Try.app run/ && : >server.log
    for file in "$@"; do touch "run/$file"; done
    launch
}
launch() {
    OS_ACTIVITY_DT_MODE=YES run/Try.app/Contents/MacOS/try >run/log 2>&1 & app=$!
}
stop() { kill "$app" 2>/dev/null || true; wait "$app" 2>/dev/null || true; app=; }
# After "ready": Sparkle's helper puts the new version in as soon as the app is gone. The next test must not begin in the middle of that.
is_in() { [ "$(installed 2>/dev/null)" = 6 ]; }
stop_ready() { stop; until_true is_in || result=1; }
result=${menu:-0}
say() { if [ "$1" = ok ]; then echo "ok     $2"; else echo "FAILED $2"; keep "$2"; [ ! -f run/log ] || grep STATE run/log || true; tail -5 run/log; result=1; fi; }
# $1: what it is. $2: what Sparkle has to say about it, so that a test that never got that far doesn't pass. $3: a file for the app.
# Sparkle's helper puts in what it has as soon as the app is gone, so this looks once more after that.
refuses() {
    start away ${3:-}
    if until_true grep -qE "$2" run/log && sleep 3 && [ "$(installed)" = 5 ] && grep -q STATE run/log && ! grep -q 'STATE.*ready' run/log && [ ! -e run/started-6 ] && [ ! -e run/started-4 ]; then
        stop; sleep 3
        if [ "$(installed)" = 5 ] && [ ! -e run/started-6 ]; then say ok "$1 is refused"; else say no "$1 is refused, also after the app is gone"; fi
    else say no "$1 is refused"; stop; fi
}

# The way a release is made: see "feed" in the Makefile.
zip_of 6 Try-6.zip
mkdir release
git init -q tags && git -C tags -c user.name=Try -c user.email=try@example.com commit -q --allow-empty -m Try && git -C tags tag mac/v0.0.5+5
"$here/../Scripts/feed.sh" site/Try-6.zip build-6/Try.app release "$site/mac.xml" "$site/vVERSION-BUILD" "$sparkle" tags <ours.key
if mkdir other && ! "$here/../Scripts/feed.sh" site/Try-6.zip build-6/Try.app other "$site/mac.xml" "$site" "$sparkle" tags <theirs.key 2>other.log && grep -q "another key" other.log && [ ! -e other/mac.xml ]; then
    say ok "another key can't sign a release"; else say no "another key can't sign a release"; fi
mkdir must && "$here/../Scripts/feed.sh" site/Try-6.zip build-6/Try.app must "$site/mac.xml" "$site" "$sparkle" tags 6 <ours.key >/dev/null || true
if grep -q '<sparkle:criticalUpdate sparkle:version="6"' must/mac.xml; then say ok "a release can say that it must not wait"; else say no "a release can say that it must not wait"; fi
sed 's/>6</>5</' must/mac.xml >site/mac.xml; mkdir forgot kept
if ! "$here/../Scripts/feed.sh" site/Try-6.zip build-6/Try.app forgot "$site/mac.xml" "$site" "$sparkle" tags <ours.key 2>forgot.log && grep -q "must not wait" forgot.log &&
    "$here/../Scripts/feed.sh" site/Try-6.zip build-6/Try.app kept "$site/mac.xml" "$site" "$sparkle" tags 0 <ours.key >/dev/null && ! grep -q critical kept/mac.xml; then
    say ok "and the next one can't forget that"; else say no "and the next one can't forget that"; fi
rm site/mac.xml
git -C tags tag mac/v0.0.6+6
if mkdir again && ! "$here/../Scripts/feed.sh" site/Try-6.zip build-6/Try.app again "$site/mac.xml" "$site" "$sparkle" tags <ours.key 2>again.log && grep -q "than the last release (6)" again.log && [ ! -e again/mac.xml ]; then
    say ok "a number that was used before, with no list online"; else say no "a number that was used before, with no list online"; fi
mkdir site/v0.0.6-6 && mv release/*.zip site/v0.0.6-6/ && mv release/mac.xml site/
start away
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "a good new version goes in and starts"; else say no "a good new version goes in and starts"; fi
stop

if [ "$(grep -c '^FROM' server.log)" -ge 2 ] && ! grep '^FROM' server.log | grep -vqE '^FROM [^ ]+ Tiptop en Accept Accept-Encoding( Cache-Control)? Connection Host( Pragma)?$'; then
    say ok "it tells the website nothing about this Mac"; else grep '^FROM' server.log; say no "it tells the website nothing about this Mac"; fi

found='found("0.0.6")'
start busy away often
if until_true says "$found dot" && sleep 3 && ! fetched .zip; then say ok "it looks while somebody is connected and says that there is one, but loads nothing"; else say no "it looks while somebody is connected and says that there is one, but loads nothing"; fi
feed 7 Try-6.zip ours.key ours.key
if until_true says 'found("0.0.7") dot' && ! fetched .zip; then say ok "and what comes hours later"; else say no "and what comes hours later"; fi
feed 6 Try-6.zip ours.key ours.key; stop
start busy; until_true says "$found dot" || true
rm run/busy
if until_true says 'ready("0.0.6") dot' && sleep 3 && [ "$(installed)" = 5 ]; then say ok "it looks afterwards, and waits while somebody is at the Mac"; else say no "it looks afterwards, and waits while somebody is at the Mac"; fi
touch run/busy run/away; sleep 4
if [ "$(installed)" = 5 ] && kill -0 "$app"; then say ok "it waits while somebody is busy"; else say no "it waits while somebody is busy"; fi
rm run/busy
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "then it goes in"; else say no "then it goes in"; fi
stop

# Somebody opens this Mac in the moment in which the app already quits.
start away late
if until_true test -e run/held && sleep 3 && [ "$(installed)" = 5 ] && kill -0 "$app"; then say ok "somebody who comes in at the last moment isn't cut off"; else say no "somebody who comes in at the last moment isn't cut off"; fi
rm -f run/busy
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and it goes in afterwards"; else say no "and it goes in afterwards"; fi
stop

# Somebody opens this Mac while a new version loads. The check would make the app stand still.
later="checked when nobody is connected"
touch slow; start away
until_true fetched .zip || true; touch run/busy; rm slow
if until_true grep -q "$later" run/log && sleep 3 && says "$found dot" && [ "$(installed)" = 5 ]; then say ok "it isn't checked while somebody is connected"; else say no "it isn't checked while somebody is connected"; fi
rm run/busy
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and it goes in afterwards, by itself"; else say no "and it goes in afterwards, by itself"; fi
stop

# With the switch off, by hand.
start manual away
if until_true says "$found dot" && sleep 3 && ! fetched .zip; then say ok "with the switch off it says that there is one, and loads nothing"; else say no "with the switch off it says that there is one, and loads nothing"; fi
touch run/busy run/press
if until_true says "waiting $found dot" && sleep 2 && ! fetched .zip; then say ok "pressed while somebody is connected, it waits"; else say no "pressed while somebody is connected, it waits"; fi
rm run/busy
if until_true says 'ready("0.0.6") dot' && sleep 3 && [ "$(installed)" = 5 ]; then say ok "then it loads, and doesn't restart without a second press"; else say no "then it loads, and doesn't restart without a second press"; fi
touch run/press
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "with that it goes in and starts"; else say no "with that it goes in and starts"; fi
stop

# Sparkle's helper doesn't see the running app. So it puts the new version in without waiting for anybody, and opens nothing.
by_itself="went in by itself"
start unseen
if until_true test -e run/started-6 && [ "$(installed)" = 6 ] && grep -q "$by_itself" run/log && until_true gone; then say ok "put in without asking: it opens again"; else say no "put in without asking: it opens again"; fi
stop
start manual unseen joins
until_true says "$found dot" || true; touch run/press
if until_true test -e run/started-6 && [ "$(installed)" = 6 ] && grep -q "$by_itself" run/log && until_true gone; then say ok "also by hand, and when somebody has just come in"; else say no "also by hand, and when somebody has just come in"; fi
stop
start
until_true says 'ready("0.0.6") dot' || true; touch run/quit
if until_true gone && until_true is_in && sleep 8 && [ ! -e run/started-6 ]; then say ok "whoever quits it finds it closed"; else say no "whoever quits it finds it closed"; fi
stop
rm -rf run && mkdir run && cp -R build-6/Try.app run/
./leave-behind "$PWD/run/Try.app" 5 'identifier "com.example.other"'; sleep 5
if [ ! -e run/started-6 ] && ! pgrep -f "open-again.*$work" >/dev/null; then say ok "an app of somebody else isn't opened, and nothing stays behind"; else say no "an app of somebody else isn't opened, and nothing stays behind"; fi
./leave-behind "$PWD/run/Try.app" 5 "identifier \"$id\""
if until_true test -e run/started-6; then say ok "ours is"; else say no "ours is"; fi

# Sparkle's helper hangs while it prepares. Sparkle has no limit for that. A big one, so that there is time to stop the helper.
cp -R build-6 build-big && mkdir build-big/Try.app/Contents/Resources && head -c 200000000 /dev/urandom >build-big/Try.app/Contents/Resources/big && codesign -f -s - build-big/Try.app 2>/dev/null
zip_of big Try-big.zip; rm -rf build-big; feed 6 Try-big.zip ours.key ours.key
no_helper() { ! pgrep -f "/Autoupdate $id " >/dev/null; }
start manual hangs
until_true says "$found dot" || true; touch run/press
if until_true says failed && [ -e run/hung ] && grep -q "takes too long" run/log && until_true no_helper && sleep 1 && says failed && ! gone; then say ok "preparing has a limit"; else say no "preparing has a limit"; fi
touch run/press
if until_true says 'ready("0.0.6") dot'; then say ok "and trying again works"; else say no "and trying again works"; fi
stop_ready
start hangs
if until_true test -e run/hung && until_true grep -q "takes too long" run/log && until_true no_helper && sleep 1 && says "$found dot"; then say ok "also when it loads by itself"; else say no "also when it loads by itself"; fi
touch run/press
if until_true says 'ready("0.0.6") dot'; then say ok "and it can be pressed then"; else say no "and it can be pressed then"; fi
stop_ready
feed 6 Try-6.zip ours.key ours.key; rm site/Try-big.zip

# Something that can't be removed lies beside the file.
touch slow; start away
until_true fetched .zip || true
held="$HOME/Library/Caches/$id/org.sparkle-project.Sparkle/PersistentDownloads/held"
mkdir -p "${held%/*}" && touch "$held" && chflags uchg "$held"; rm slow
if until_true grep -q "The update can't be removed" run/log && until_true gone && sleep 3 && [ "$(installed)" = 5 ] && [ ! -e run/started-6 ]; then say ok "what can't be taken away ends the app"; else say no "what can't be taken away ends the app"; fi
stop
# Started again, it must stay open, however often it tries.
rm -f run/state; : >server.log; launch
if until_true grep -q "no new one is loaded" run/log && until_true says quiet && sleep 5 && ! gone && ! grep -q GET server.log && [ "$(installed)" = 5 ]; then say ok "started again, it stays open and loads nothing"; else say no "started again, it stays open and loads nothing"; fi
touch run/press
if until_true says failed && sleep 3 && ! gone && ! grep -q GET server.log && [ "$(installed)" = 5 ]; then say ok "and by hand it says that it didn't work"; else say no "and by hand it says that it didn't work"; fi
chflags nouchg "$held"; touch run/press
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and it goes in as soon as that is gone"; else say no "and it goes in as soon as that is gone"; fi
stop

touch slow; start manual
until_true says "$found dot" || true; touch run/press
until_true fetched .zip || true; touch run/busy; rm slow
if until_true grep -q "$later" run/log && until_true says "waiting $found dot" && sleep 3 && says "waiting $found dot"; then say ok "loaded by hand while somebody is connected: it says that it waits"; else say no "loaded by hand while somebody is connected: it says that it waits"; fi
rm run/busy
if until_true says 'ready("0.0.6") dot' && sleep 3 && [ "$(installed)" = 5 ]; then say ok "and it is ready afterwards"; else say no "and it is ready afterwards"; fi
stop_ready

touch half
start manual
until_true says "$found dot" || true; touch run/press
if until_true says offline && [ "$(installed)" = 5 ]; then say ok "the connection is lost halfway: it says so, and the old one stays"; else say no "the connection is lost halfway: it says so, and the old one stays"; fi
rm half; touch run/press
if until_true says 'ready("0.0.6") dot'; then say ok "and it works when tried again"; else say no "and it works when tried again"; fi
stop_ready
touch half; start away
if until_true fetched .zip && sleep 4 && says "$found dot" && [ "$(installed)" = 5 ]; then say ok "by itself it only says that there is one, and the old one stays"; else say no "by itself it only says that there is one, and the old one stays"; fi
rm half; stop
# It stands still until the system gives up, after about a minute. That is no reason to leave this version out until tomorrow.
twice() { [ "$(grep -c 'GET /[^ ]*\.zip' server.log)" -ge 2 ]; }
touch slow; start away often
if until_true twice; then say ok "a download that stands still is tried again"; else say no "a download that stands still is tried again"; fi
rm slow
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and goes in then"; else say no "and goes in then"; fi
stop

touch broken; start manual
until_true fetched mac.xml || true; sleep 1; touch run/press
if until_true says failed; then say ok "a list that can't be had"; else say no "a list that can't be had"; fi
rm broken; stop

cp site/mac.xml good.xml; head -c 400 good.xml >site/mac.xml; start manual
until_true fetched mac.xml || true; sleep 1; touch run/press
if until_true grep -qE "STATE (failed|unsafe)" run/log && [ "$(installed)" = 5 ]; then say ok "half a list is refused"; else say no "half a list is refused"; fi
cp good.xml site/mac.xml; stop

# Looking by itself, and one that must not wait.
looks() { [ "$(grep -c "GET /.*${2:-mac.xml}" server.log)" -ge "$1" ]; }
at_most() { [ "$(grep -c 'GET /mac.xml' server.log)" -le "$1" ]; }
[ "$(plutil -extract SUScheduledCheckInterval raw build-5/Try.app/Contents/Info.plist)" = 3600 ] && say ok "Sparkle's own look comes every hour" || say no "Sparkle's own look comes every hour"
feed 5 Try-6.zip ours.key ours.key; start manual often
if until_true looks 3 && says upToDate; then say ok "it looks again and again"; else say no "it looks again and again"; fi
feed 6 Try-6.zip ours.key ours.key
if until_true says "$found dot"; then say ok "and finds what came since, with the dot"; else say no "and finds what came since, with the dot"; fi
feed 7 Try-6.zip ours.key ours.key
if until_true says 'found("0.0.7") dot'; then say ok "and what came while that waited for a press"; else say no "and what came while that waited for a press"; fi
stop

feed 5 Try-6.zip ours.key ours.key; start manual real
until_true says upToDate || true; touch run/front; sleep 2; touch run/wake; sleep 4
if looks 1 && at_most 1; then say ok "to the front and awake within ten minutes: no second look"; else say no "to the front and awake within ten minutes: no second look"; fi
stop; launch; sleep 6
if at_most 1; then say ok "nor when it is started again"; else say no "nor when it is started again"; fi
stop; defaults write $id SULastCheckTime -date "$(date -u -v-20M '+%Y-%m-%d %H:%M:%S +0000')"; launch
if until_true looks 2; then say ok "started after twenty minutes, it looks"; else say no "started after twenty minutes, it looks"; fi
stop
start manual short
until_true says upToDate || true; sleep 7; touch run/front
if until_true looks 2 && sleep 7 && touch run/wake && until_true looks 3; then say ok "it looks when it comes to the front and when the Mac wakes"; else say no "it looks when it comes to the front and when the Mac wakes"; fi
stop

feed 6 Try-6.zip ours.key ours.key
touch slow; start
if until_true fetched .zip && until_true says "$found dot"; then say ok "the dot is there while one loads by itself"; else say no "the dot is there while one loads by itself"; fi
rm slow
if until_true says 'ready("0.0.6") dot' && touch run/busy run/away && sleep 3 && says 'ready("0.0.6") dot' && [ "$(installed)" = 5 ]; then
    say ok "and while it waits, also for the end of a connection"; else say no "and while it waits, also for the end of a connection"; fi
stop_ready

feed 6 Try-6.zip ours.key ours.key; start manual often
until_true says "$found dot" || true
must='<sparkle:criticalUpdate/>'; feed 6 Try-6.zip ours.key ours.key
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "one that must not wait goes in with the switch off, while somebody is at the Mac"; else say no "one that must not wait goes in with the switch off, while somebody is at the Mac"; fi
stop
for switch in manual ""; do
    start $switch busy
    if until_true says "$found dot" && sleep 3 && ! fetched .zip; then say ok "it isn't loaded while somebody is connected (${switch:-automatic})"; else say no "it isn't loaded while somebody is connected (${switch:-automatic})"; fi
    stop; start $switch late
    if until_true test -e run/held && sleep 4 && [ "$(installed)" = 5 ] && kill -0 "$app"; then say ok "it cuts nobody off (${switch:-automatic})"; else say no "it cuts nobody off (${switch:-automatic})"; fi
    rm -f run/busy
    if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and goes in afterwards (${switch:-automatic})"; else say no "and goes in afterwards (${switch:-automatic})"; fi
    stop
done
must='<sparkle:criticalUpdate sparkle:version="5"/>'; feed 6 Try-6.zip ours.key ours.key; start manual
if until_true says "$found dot" && sleep 3 && ! fetched .zip; then say ok "a copy that isn't older than the number may wait"; else say no "a copy that isn't older than the number may wait"; fi
stop; must=

# A list that isn't there yet.
rm site/mac.xml; start away often
if until_true looks 3 && says quiet && ! gone; then say ok "no list there yet: it says nothing and goes on"; else say no "no list there yet: it says nothing and goes on"; fi
feed 6 Try-6.zip ours.key ours.key
if until_true test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and what comes then goes in"; else say no "and what comes then goes in"; fi
stop

# A few Macs first: their settings name the early list, where a version is marked that not everybody gets yet.
first() { defaults write $id SUFeedURL "${1:-$site/early.xml}"; }
asked_only() { ! grep GET server.log | grep '\.xml' | grep -v "GET /$1 " >/dev/null; }
again() { stop; "$@"; defaults delete $id SULastCheckTime 2>/dev/null || true; : >server.log; rm -f run/state; launch; }
must='<sparkle:channel>first</sparkle:channel>'; feed 6 Try-6.zip ours.key ours.key; must=; mv site/mac.xml site/early.xml
feed 5 Try-6.zip ours.key ours.key
start away often
if until_true looks 3 && ! fetched .zip && asked_only mac.xml && grep -q '^PACE 2700 3600 600 600$' run/log; then say ok "every other Mac asks the usual list, at the usual pace"; else say no "every other Mac asks the usual list, at the usual pace"; fi
cp site/early.xml site/mac.xml; : >server.log
if until_true looks 3 && ! fetched .zip && [ "$(installed)" = 5 ] && ! grep -q 'STATE.*found' run/log; then say ok "and takes no marked version, also when the early list lies there"; else say no "and takes no marked version, also when the early list lies there"; fi
touch run/press
if until_true says upToDate; then say ok "nor by hand"; else say no "nor by hand"; fi
feed 5 Try-6.zip ours.key ours.key; again first
if until_true test -e run/started-6 && [ "$(installed)" = 6 ] && asked_only early.xml && grep -q '^PACE 270 330 240 120$' run/log; then say ok "a Mac that is first asks the early list, at its own pace, and takes it"; else say no "a Mac that is first asks the early list, at its own pace, and takes it"; fi
stop
# The same list in any other place: another folder, another name for the same website, more behind the address.
mkdir site/other && cp site/early.xml site/other/
for other in "$site/other/early.xml" "http://localhost:$port/early.xml" "$site/early.xml?more" "$site//early.xml"; do
    start away often; until_true says upToDate || true; again first "$other"
    if until_true looks 3 early.xml && ! fetched .zip && [ "$(installed)" = 5 ] && ! grep -q 'STATE.*found' run/log && grep -q '^PACE 2700 ' run/log; then say ok "a marked version from ${other#http://} brings nothing"; else say no "a marked version from ${other#http://} brings nothing"; fi
    stop
done
rm -r site/other
start; until_true says upToDate || true; again first
if until_true says 'ready("0.0.6") dot' && touch run/away-600 && sleep 3 && [ "$(installed)" = 5 ] && touch run/away-120 && until_true test -e run/started-6; then say ok "and it goes in after two quiet minutes"; else say no "and it goes in after two quiet minutes"; fi
stop
start; until_true says upToDate || true; touch run/away-120; feed 6 Try-6.zip ours.key ours.key; again true
if until_true says 'ready("0.0.6") dot' && sleep 3 && [ "$(installed)" = 5 ] && touch run/away-600 && until_true test -e run/started-6; then say ok "everybody else waits for ten"; else say no "everybody else waits for ten"; fi
stop
ago() { defaults write $id SULastCheckTime -date "$(date -u -v-5M '+%Y-%m-%d %H:%M:%S +0000')"; }
feed 5 Try-6.zip ours.key ours.key; cp site/mac.xml site/early.xml
start manual real; until_true says upToDate || true; stop; ago; : >server.log; launch; sleep 6
if ! grep -q GET server.log; then say ok "five minutes after the last look nobody else looks at the start"; else say no "five minutes after the last look nobody else looks at the start"; fi
stop; first; ago; launch
if until_true fetched early.xml; then say ok "but a Mac that is first does"; else say no "but a Mac that is first does"; fi
stop
must='<sparkle:channel>first</sparkle:channel>'; feed 6 Try-6.zip ours.key ours.key; must=; sed -i '' 's/<sparkle:channel>first<.sparkle:channel>//' site/mac.xml
refuses "a mark that somebody else took off" 'feed is improperly signed'

# Somebody whom the owner invited. mac.xml has nothing new, and early.xml a version that is marked.
must='<sparkle:channel>first</sparkle:channel>'; feed 6 Try-6.zip ours.key ours.key; must=; mv site/mac.xml site/early.xml
feed 5 Try-6.zip ours.key ours.key
number=0123456789abcdef0123456789abcdef link=com.biskremer.tiptop://test/
in_list() { echo "{\"testers\": [\"$(printf %s "$1" | shasum -a 256 | cut -d ' ' -f 1)\"]}" >site/testers.json; }
kept() { [ "$(defaults read $id TestVersions 2>/dev/null)" = "$1" ]; }
opens() { printf %s "$1" >run/link.new; mv run/link.new run/link; until_true test ! -e run/link; }
before() { [ "$(grep -oE "GET /(testers.json|${1:-[a-z]*.xml})" server.log | head -1)" = "GET /testers.json" ]; }
in_list $number; start away often; until_true looks 1
opens "${link}open"; opens "com.biskremer.tiptop:/apple?code=$number&state=$number"; opens "$link${number}0"; touch run/busy; opens $link$number; rm run/busy; sleep 1
if ! grep -q ASKED run/log; then say ok "any other link asks nothing, nor does a good one while somebody is connected"; else say no "any other link asks nothing, nor does a good one while somebody is connected"; fi
opens $link$number; opens ${link}fedcba9876543210fedcba9876543210; : >server.log; until_true looks 2
if [ "$(grep ASKED run/log)" = "ASKED $number" ] && kept "" && asked_only mac.xml && ! fetched testers.json; then say ok "a good one asks once, and alone it changes nothing"; else say no "a good one asks once, and alone it changes nothing"; fi
: >server.log; touch run/yes
if until_true test -e run/started-6 && [ "$(installed)" = 6 ] && kept $number && before early.xml; then say ok "after a yes the list of testers comes first, and then the marked version goes in"; else say no "after a yes the list of testers comes first, and then the marked version goes in"; fi
if ! grep '^FROM /testers' server.log | grep -vqE '^FROM [^ ]+ Tiptop en Accept Accept-Encoding( Cache-Control)? Connection Host( Pragma)?$'; then say ok "it tells the website no more about this Mac than any other look"; else grep '^FROM' server.log; say no "it tells the website no more about this Mac than any other look"; fi
stop
takes_part() { defaults write $id TestVersions $number; [ -z "${1:-}" ] || defaults write $id TestVersionsSeen $number; }
start manual often; until_true looks 1; echo '{"testers": [' >site/testers.json; again takes_part
if until_true looks 2 && before && asked_only mac.xml && kept $number; then say ok "nobody becomes a tester by a broken list"; else say no "nobody becomes a tester by a broken list"; fi
again takes_part seen
if until_true says "$found dot" && asked_only early.xml && fetched testers.json; then say ok "but somebody who is one stays one"; else say no "but somebody who is one stays one"; fi
: >server.log; echo '{"testers": []}' >site/testers.json
if until_true looks 2 && kept "" && until_true says upToDate; then say ok "removed: the number is forgotten, and the usual list counts again"; else say no "removed: the number is forgotten, and the usual list counts again"; fi
in_list $number; again takes_part
if until_true says "$found dot" && touch run/stop && until_true kept "" && until_true says upToDate; then say ok "and so it is after Stop"; else say no "and so it is after Stop"; fi
stop; rm site/testers.json site/early.xml

cp site/Try-6.zip good.zip
feed 6 Try-6.zip ours.key ours.key
python3 - site/Try-6.zip <<'PY'
import sys
data = bytearray(open(sys.argv[1], "rb").read()); data[len(data) // 2] ^= 1; open(sys.argv[1], "wb").write(data)
PY
refuses "a changed file" "refused: the update key didn't sign it"
start manual
until_true says "$found dot" || true; touch run/press
if until_true says unsafe && [ "$(installed)" = 5 ]; then say ok "and by hand it says that it wasn't safe"; else say no "and by hand it says that it wasn't safe"; fi
stop
start away often
if until_true looks 4 && says "$found dot" && [ "$(grep -c 'GET /Try-6.zip' server.log)" = 1 ]; then say ok "by itself it loads a refused one only once, and it is still there to press"; else say no "by itself it loads a refused one only once, and it is still there to press"; fi
stop
cp good.zip site/Try-6.zip
feed 6 Try-6.zip theirs.key ours.key; refuses "a file signed with another key" "refused: the update key didn't sign it"
feed 6 Try-6.zip ours.key ours.key "" 1; refuses "a file of another size" "refused: it doesn't have the size in the list"
feed 6 Try-6.zip ours.key ours.key; refuses "an app that isn't signed by us" "refused: it isn't signed by us" strict
start manual strict
until_true says "$found dot" || true; touch run/press
if until_true says unsafe && [ "$(installed)" = 5 ]; then say ok "and by hand it says that it wasn't safe either"; else say no "and by hand it says that it wasn't safe either"; fi
stop
mkdir two && cp -R build-6/Try.app two/ && cp -R build-6/Try.app two/Other.app && ditto -c -k --sequesterRsrc two site/Try-two.zip
feed 6 Try-two.zip ours.key ours.key; refuses "a second app beside ours" "refused: there is something else in it"
cp -R build-6/Try.app build-6/Changed.app && echo changed >>build-6/Changed.app/Contents/Info.plist && mkdir changed && mv build-6/Changed.app changed/Try.app && ditto -c -k --sequesterRsrc --keepParent changed/Try.app site/Try-changed.zip
feed 6 Try-changed.zip ours.key ours.key; refuses "an app that was changed after signing" "refused: it isn't signed by us"
mkdir link && ln -s "$work/build-6/Try.app" link/Try.app && ditto -c -k --sequesterRsrc link site/Try-link.zip
zipinfo site/Try-link.zip | grep '^l.* Try\.app$' >/dev/null || say no "the zip for the next check holds a link"
feed 6 Try-link.zip ours.key ours.key; refuses "a link to a good app" "refused: there is something else in it"
rm site/Try-two.zip site/Try-changed.zip site/Try-link.zip
feed 6 Try-6.zip ours.key theirs.key; refuses "a list signed with another key" 'feed is improperly signed'
feed 6 Try-6.zip ours.key ours.key; sed -i '' 's/0\.0\.6/0.0.7/' site/mac.xml; refuses "a changed list" 'feed is improperly signed'
feed 6 Try-6.zip ours.key ours.key; sed -i '' '/sparkle-signatures/,$d' site/mac.xml; refuses "a list without a signature" 'feed is improperly signed'
feed 6 Try-6.zip ours.key ours.key "$id.other"; refuses "a list for another app" 'feed is rejected'
zip_of 4 Try-4.zip
feed 4 Try-4.zip ours.key ours.key; refuses "an older version" 'signature is correct for appcast'
if grep -q Try-4.zip server.log; then say no "and not even fetched"; else say ok "and not even fetched"; fi
feed 6 Try-4.zip ours.key ours.key; refuses "an older version that says it is newer" 'Refusing to downgrade'
feed 5 Try-6.zip ours.key ours.key; start manual
if until_true says upToDate; then say ok "nothing new: up to date"; else say no "nothing new: up to date"; fi
stop
exit $result
