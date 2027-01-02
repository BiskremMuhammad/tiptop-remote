#!/bin/bash
# Packs a finished, unsigned app. The same commit gives the same Mac app, whichever Mac built it, so two builds can be compared. For iPhone all but
# Assets.car: Apple's tool puts two entries of it in one order or the other, by chance.
#   zip.sh <the app> <its Info.plist> <the new zip>
# The other half is in both App.xcconfig: without it the program itself holds the names of the folders that it was built in.
set -euo pipefail
app=$1 info=$2 zip=$3
when=$(git -C "$(dirname "$0")" log -1 --format=%ct)
# Xcode writes the macOS of the Mac that built it. Nothing reads it, so it is one fixed value: the one that GitHub's Macs had on 2 January 2027.
plutil -replace BuildMachineOSBuild -string 26A434 "$info"
# A binary list holds its entries in any order. Through the other form and back they are always in the same one.
if [ "$(head -c 6 "$info")" = bplist ]; then plutil -convert xml1 "$info"; plutil -convert binary1 "$info"; fi
# A zip holds each file's time and rights, and the order in which they went in.
find "$app" -exec env TZ=UTC touch -h -t "$(TZ=UTC date -r "$when" +%Y%m%d%H%M.%S)" {} +
chmod -R u=rwX,go=rX "$app"
mkdir -p "$(dirname "$zip")"; zip=$(cd "$(dirname "$zip")" && pwd)/$(basename "$zip"); rm -f "$zip"
cd "$(dirname "$app")"
# Without who owns the files (-X; ditto writes it down), and links as links (-y). Whoever takes it refuses a zip with more in it than the app.
find "$(basename "$app")" -print | LC_ALL=C sort | TZ=UTC /usr/bin/zip -q -X -y -@ "$zip"
