#!/bin/bash
# Starts the finished Mac app once, for 15 seconds. A version that doesn't start would reach everybody, and couldn't load the one that repairs it.
#   starts.sh <the app, or its zip>
# It starts a copy, signed only for this machine, and never touches what is handed on. The copy gets no network, so it never reaches the real server.
# GitHub's Macs may have no security chip. Then the app only says so in its window. So this finds an app that doesn't open, not a mistake behind its keys.
set -euo pipefail
stop() { echo "The Mac app doesn't start: $1" >&2; [ ! -s "$work/said" ] || tail -20 "$work/said" >&2; exit 1; }
work=$(mktemp -d) pid=
trap '[ -z "$pid" ] || kill -9 "$pid" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/copy"
case $1 in *.zip) ditto -x -k "$1" "$work/copy";; *) ditto "$1" "$work/copy/$(basename "$1")";; esac
app=$(find "$work/copy" -maxdepth 1 -name '*.app')
[ -d "$app" ] || stop "there isn't exactly one app."
says() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
# On somebody's own Mac it would take that person's real devices and keys.
[ -n "${GITHUB_ACTIONS:-}" ] || [ "$(says CFBundleIdentifier)" != com.biskremer.tiptop ] || { echo "Only on GitHub's Macs." >&2; exit 2; }
codesign --force --deep --sign - "$app" 2>/dev/null
name=$(says CFBundleExecutable) reports=$HOME/Library/Logs/DiagnosticReports
crash() { [ ! -d "$reports" ] || find "$reports" -name "$name*" -type f -newer "$work/began"; }
touch "$work/began"
sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' "$app/Contents/MacOS/$name" >"$work/said" 2>&1 &
pid=$!
for _ in $(seq 15); do
    sleep 1
    kill -0 "$pid" 2>/dev/null && continue
    code=0; wait "$pid" 2>/dev/null || code=$?; pid=
    # macOS writes its report a moment later.
    sleep 5; crash | while read -r report; do head -c 6000 "$report" >&2; done
    stop "it ended by itself with $code."
done
[ -z "$(crash)" ] || stop "it left a crash report: $(crash)"
kill "$pid"
for _ in $(seq 5); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
echo "The Mac app starts, and ran for 15 seconds."
