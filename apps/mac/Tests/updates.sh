#!/bin/bash
# make test-updates: a changed, foreign or older version is refused, and a good one waits until nobody is busy. By itself and by hand.
# With the app's own Updates.swift and Info.plist, throwaway keys, and a server on this Mac only.
# $1: Sparkle, with its bin. $2: a folder to build in.
set -euo pipefail
sparkle=$1 work=$2 here=$(cd "$(dirname "$0")" && pwd)
id=com.biskremer.tiptop.update-test
rm -rf "$work" && mkdir -p "$work/site" && cd "$work"
server= app=
finish() {
    [ -z "$app" ] || kill "$app" 2>/dev/null || true
    [ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null || true
    rm -rf "$work" "$HOME/Library/Caches/$id" "$HOME/Library/HTTPStorages/$id"
    defaults delete $id 2>/dev/null || true
}
trap finish EXIT
framework=$(find "$sparkle" -type d -name Sparkle.framework -path '*macos*' | head -1); [ -n "$framework" ] || framework=$sparkle/Sparkle.framework
cp "$here/updates.swift" main.swift
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14" -F "$(dirname "$framework")" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -o try "$here/../Sources/Updates.swift" main.swift
export DYLD_FRAMEWORK_PATH=$(dirname "$framework")
ours=$(./try keys "$work/ours.key") theirs=$(./try keys "$work/theirs.key")
unset DYLD_FRAMEWORK_PATH

# While there is a file "half", a new version breaks off in the middle. With "broken", the list can't be had.
cat >server.py <<'PY'
import functools, http.server, os
class Site(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith(".xml") and os.path.exists("broken"): return self.send_error(500)
        if not self.path.endswith(".zip") or not os.path.exists("half"): return super().do_GET()
        data = open("site" + self.path, "rb").read()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data[:len(data) // 2]); self.close_connection = True
site = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Site, directory="site"))
print("port", site.server_port); site.serve_forever()
PY
python3 -u server.py >server.log 2>&1 & server=$!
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
# $1: the build it claims. $2: the file. $3: the file's key. $4: the list's key. $5: for which app.
feed() {
    cat >site/mac.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>Try</title><sparkle:bundleIdentifier>${5:-$id}</sparkle:bundleIdentifier>
<item><title>0.0.$1</title><sparkle:version>$1</sparkle:version><sparkle:shortVersionString>0.0.$1</sparkle:shortVersionString>
<enclosure url="$site/$2" length="$(stat -f %z "site/$2")" type="application/octet-stream" sparkle:edSignature="$(signature "$3" "site/$2")"/></item></channel></rss>
XML
    "$sparkle/bin/sign_update" --ed-key-file "$4" site/mac.xml >/dev/null
}
installed() { plutil -extract CFBundleVersion raw run/Try.app/Contents/Info.plist; }
# What the row says right now.
says() { [ "$(cat run/state 2>/dev/null)" = "$1" ]; }
fetched() { grep -q "GET /$1" server.log; }
# $1: seconds, then what has to become true.
until_true() { local end=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $end ] || return 1; sleep 0.2; done; }
start() {
    rm -rf run "$HOME/Library/Caches/$id" && defaults delete $id 2>/dev/null || true
    mkdir run && cp -R build-5/Try.app run/ && : >server.log
    for file in "$@"; do touch "run/$file"; done
    OS_ACTIVITY_DT_MODE=YES run/Try.app/Contents/MacOS/try >run/log 2>&1 & app=$!
}
stop() { kill "$app" 2>/dev/null || true; wait "$app" 2>/dev/null || true; app=; }
result=0
say() { if [ "$1" = ok ]; then echo "ok     $2"; else echo "FAILED $2"; [ ! -f run/log ] || grep STATE run/log || true; tail -5 run/log; result=1; fi; }
# $1: what it is. $2: what Sparkle has to say about it, so that a test that never got that far doesn't pass.
refuses() {
    start away
    if until_true 40 grep -qE "$2" run/log && sleep 3 && [ "$(installed)" = 5 ] && grep -q STATE run/log && ! grep -q 'STATE.*ready' run/log && [ ! -e run/started-6 ] && [ ! -e run/started-4 ]; then say ok "$1 is refused"; else say no "$1 is refused"; fi
    stop
}

# The way a release is made: see "feed" in the Makefile.
zip_of 6 Try-6.zip
"$sparkle/bin/generate_appcast" --ed-key-file ours.key --download-url-prefix "$site/" -o site/mac.xml site >/dev/null
start away
if until_true 60 test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "a good new version goes in and starts"; else say no "a good new version goes in and starts"; fi
stop

start busy
sleep 5
if ! grep -q mac.xml server.log; then say ok "it doesn't look while somebody is busy"; else say no "it doesn't look while somebody is busy"; fi
rm run/busy
if until_true 60 says 'ready("0.0.6") dot' && sleep 3 && [ "$(installed)" = 5 ]; then say ok "it looks afterwards, and waits while somebody is at the Mac"; else say no "it looks afterwards, and waits while somebody is at the Mac"; fi
touch run/busy run/away; sleep 4
if [ "$(installed)" = 5 ] && kill -0 "$app"; then say ok "it waits while somebody is busy"; else say no "it waits while somebody is busy"; fi
rm run/busy
if until_true 60 test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "then it goes in"; else say no "then it goes in"; fi
stop

# Somebody opens this Mac in the moment in which the app already quits.
start away late
if until_true 60 test -e run/held && sleep 3 && [ "$(installed)" = 5 ] && kill -0 "$app"; then say ok "somebody who comes in at the last moment isn't cut off"; else say no "somebody who comes in at the last moment isn't cut off"; fi
rm -f run/busy
if until_true 60 test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "and it goes in afterwards"; else say no "and it goes in afterwards"; fi
stop

# With the switch off, by hand.
found='found("0.0.6")'
start manual away
if until_true 60 says "$found dot" && sleep 3 && ! fetched Try-6.zip; then say ok "with the switch off it says that there is one, and loads nothing"; else say no "with the switch off it says that there is one, and loads nothing"; fi
touch run/busy run/press
if until_true 10 says "waiting $found" && sleep 2 && ! fetched Try-6.zip; then say ok "pressed while somebody is connected, it waits"; else say no "pressed while somebody is connected, it waits"; fi
rm run/busy
if until_true 60 says 'ready("0.0.6") dot' && sleep 3 && [ "$(installed)" = 5 ]; then say ok "then it loads, and doesn't restart without a second press"; else say no "then it loads, and doesn't restart without a second press"; fi
touch run/press
if until_true 60 test -e run/started-6 && [ "$(installed)" = 6 ]; then say ok "with that it goes in and starts"; else say no "with that it goes in and starts"; fi
stop

touch half
start manual
until_true 60 says "$found dot" || true; touch run/press
if until_true 60 says offline && [ "$(installed)" = 5 ]; then say ok "the connection is lost halfway: it says so, and the old one stays"; else say no "the connection is lost halfway: it says so, and the old one stays"; fi
rm half; touch run/press
if until_true 60 says 'ready("0.0.6") dot'; then say ok "and it works when tried again"; else say no "and it works when tried again"; fi
stop
touch half; start away
if until_true 40 fetched Try-6.zip && sleep 4 && says quiet && [ "$(installed)" = 5 ]; then say ok "by itself it says nothing about that, and the old one stays"; else say no "by itself it says nothing about that, and the old one stays"; fi
rm half; stop

touch broken; start manual
until_true 20 fetched mac.xml || true; sleep 1; touch run/press
if until_true 30 says failed; then say ok "a list that can't be had"; else say no "a list that can't be had"; fi
rm broken; stop

cp site/mac.xml good.xml; head -c 400 good.xml >site/mac.xml; start manual
until_true 20 fetched mac.xml || true; sleep 1; touch run/press
if until_true 30 grep -qE "STATE (failed|unsafe)" run/log && [ "$(installed)" = 5 ]; then say ok "half a list is refused"; else say no "half a list is refused"; fi
cp good.xml site/mac.xml; stop

cp site/Try-6.zip good.zip
feed 6 Try-6.zip ours.key ours.key
python3 - site/Try-6.zip <<'PY'
import sys
data = bytearray(open(sys.argv[1], "rb").read()); data[len(data) // 2] ^= 1; open(sys.argv[1], "wb").write(data)
PY
refuses "a changed file" 'validation before unarchiving failed'
start manual
until_true 60 says "$found dot" || true; touch run/press
if until_true 60 says unsafe && [ "$(installed)" = 5 ]; then say ok "and by hand it says that it wasn't safe"; else say no "and by hand it says that it wasn't safe"; fi
stop
cp good.zip site/Try-6.zip
feed 6 Try-6.zip theirs.key ours.key; refuses "a file signed with another key" 'validation before unarchiving failed'
feed 6 Try-6.zip ours.key theirs.key; refuses "a list signed with another key" 'feed is improperly signed'
feed 6 Try-6.zip ours.key ours.key; sed -i '' 's/0\.0\.6/0.0.7/' site/mac.xml; refuses "a changed list" 'feed is improperly signed'
feed 6 Try-6.zip ours.key ours.key "$id.other"; refuses "a list for another app" 'feed is rejected'
zip_of 4 Try-4.zip
feed 4 Try-4.zip ours.key ours.key; refuses "an older version" 'signature is correct for appcast'
if grep -q Try-4.zip server.log; then say no "and not even fetched"; else say ok "and not even fetched"; fi
feed 6 Try-4.zip ours.key ours.key; refuses "an older version that says it is newer" 'Refusing to downgrade'
feed 5 Try-6.zip ours.key ours.key; start manual
if until_true 40 says upToDate; then say ok "nothing new: up to date"; else say no "nothing new: up to date"; fi
stop
exit $result
