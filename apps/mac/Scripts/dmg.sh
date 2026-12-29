#!/bin/bash
# The Mac download for the website: a disk image with the app, a shortcut to Applications and a picture behind them.
# Builds and changes nothing in the app: it comes out of the zip that is already released, and is compared with it at the end.
# Uses only what macOS has, never controls Finder, publishes nothing. The updates keep using the zip.
#
#   dmg.sh make <zip> <picture folder> <new .dmg>   the image, not signed. The folder has background.png,
#                                                   background@2x.png and layout.txt with one line: width height icon app-x app-y applications-x applications-y
#   dmg.sh finish <.dmg> <zip> <finished .dmg> [<key file> <key id> [<issuer>]]
#                                                   signs a copy with our Developer ID, sends it to Apple for the scan, attaches the
#                                                   answer and checks it. Without a key it asks for the Apple ID and an app-specific
#                                                   password. Stores neither. With a key from App Store Connect it needs no password.
#   dmg.sh check <.dmg> <zip>                       looks at a finished one: signature, Apple's answer, and the app inside
set -euo pipefail
name="Tiptop Remote" team=28ZZZUC7C5 here=$(cd "$(dirname "$0")" && pwd)
# Points. The title bar comes on top of the height (32 on macOS 27). The picture starts at the top left of the window
# and is larger, so that a window somebody pulls bigger has no white edge.
bar=32
# The picture is the only hidden file that Finder shows to people who look at hidden files. It must be inside the window, or the
# window scrolls. Its icon is empty, and it is behind the app with its name on the middle of the app's icon.
picture=.background.tiff
stop() { echo "$1" >&2; exit 1; }

# Not in the home folder: the link to the picture also notes where the image was, and that goes out with it.
work=$(mktemp -d /private/tmp/tiptop-dmg.XXXXXX) mounted=
clean() { [ -z "$mounted" ] || hdiutil detach -quiet "$mounted" || hdiutil detach -force -quiet "$mounted" || true; rm -rf "$work"; }
trap clean EXIT

unpack() { mkdir "$work/zip" && ditto -x -k "$1" "$work/zip" && [ -d "$work/zip/$name.app" ] || stop "There is no $name.app in $1."; }

# Every file, link, right and attribute of an app, in one list.
list() { /usr/bin/python3 -I - "$1" <<'P'
import ctypes, hashlib, os, stat, sys
libc = ctypes.CDLL(None)
libc.listxattr.restype = libc.getxattr.restype = ctypes.c_ssize_t
libc.listxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_int]
libc.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
def attributes(path):
    path, found = os.fsencode(path), []
    size = libc.listxattr(path, None, 0, 1)
    if size < 0: sys.exit("can't read the attributes")
    names = ctypes.create_string_buffer(size or 1)
    libc.listxattr(path, names, size, 1)
    for name in sorted(names.raw[:size].split(b"\0")[:-1]):
        # macOS notes here on its own which program made a file.
        if name == b"com.apple.provenance": continue
        long = libc.getxattr(path, name, None, 0, 0, 1)
        value = ctypes.create_string_buffer(long or 1)
        libc.getxattr(path, name, value, long, 0, 1)
        found.append(name.decode() + "=" + hashlib.sha256(value.raw[:long]).hexdigest())
    return " ".join(found)
top = sys.argv[1]
paths = [top] + [os.path.join(at, n) for at, dirs, files in os.walk(top) for n in dirs + files]
for path in sorted(paths):
    mode = os.lstat(path).st_mode
    if stat.S_ISLNK(mode): inside = "-> " + os.readlink(path)
    elif stat.S_ISREG(mode):
        with open(path, "rb") as file: inside = hashlib.sha256(file.read()).hexdigest()
    else: inside = "folder"
    print(os.path.relpath(path, top), oct(mode), inside, attributes(path))
P
}

# $1: an image. $2: more for hdiutil. Shows nothing on the screen.
mount() {
    [ ! -e "/Volumes/$name" ] || stop "Something named $name is already open under /Volumes. Close it first."
    hdiutil attach -quiet -nobrowse -noautoopen $2 "$1"
    mounted="/Volumes/$name"; [ -d "$mounted" ] || stop "The image didn't open."
}
unmount() { hdiutil detach -quiet "$mounted" || { sleep 3; hdiutil detach -quiet "$mounted"; }; mounted=; }

same_app() {
    list "$work/zip/$name.app" >"$work/released"; list "$mounted/$name.app" >"$work/inside"
    cmp -s "$work/released" "$work/inside" || { diff "$work/released" "$work/inside" | head; stop "The app on the image isn't the released one."; }
    codesign --verify --deep --strict -R="anchor apple generic and identifier \"com.biskremer.tiptop\" and certificate leaf[subject.OU] = \"$team\"" "$mounted/$name.app"
    xcrun stapler validate -q "$mounted/$name.app"
    [ "$(ls -A "$mounted" | sort | paste -sd / -)" = "$(printf '%s\n' .DS_Store "$picture" Applications "$name.app" | sort | paste -sd / -)" ] || stop "Something else is on the image: $(ls -A "$mounted" | paste -sd ' ' -)"
    [ "$(readlink "$mounted/Applications")" = /Applications ] || stop "The shortcut to Applications is wrong."
    echo "The app inside is the released one: $(wc -l <"$work/inside" | tr -d ' ') files and folders, all the same."
}

finished() {
    codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$1" || stop "The image isn't signed by us."
    xcrun stapler validate -q "$1" || stop "Apple's answer isn't attached."
    spctl --assess --type open --context context:primary-signature -v "$1" || stop "macOS would warn about it."
}

case "${1:-}" in
make)
    [ $# = 4 ] || stop "dmg.sh make <zip> <picture folder> <new .dmg>"
    zip=$2 pictures=$3 out=$4
    [ ! -e "$out" ] || stop "$out is already there."
    [[ "$(cat "$pictures/layout.txt")" =~ ^([0-9]+)\ ([0-9]+)\ ([0-9]+)\ ([0-9]+)\ ([0-9]+)\ ([0-9]+)\ ([0-9]+)$ ]] || stop "layout.txt needs seven numbers in one line."
    width=${BASH_REMATCH[1]} height=${BASH_REMATCH[2]} icon=${BASH_REMATCH[3]} app_x=${BASH_REMATCH[4]} app_y=${BASH_REMATCH[5]}
    applications_at=${BASH_REMATCH[6]},${BASH_REMATCH[7]}
    wide() { sips -g "pixel$2" "$1" | awk '/pixel/ {print $2}'; }
    one=$pictures/background.png two=$pictures/background@2x.png
    w=$(wide "$one" Width) h=$(wide "$one" Height)
    [ "$w" -ge $width ] && [ "$h" -ge $height ] || stop "The picture is ${w}x$h, smaller than the window (${width}x$height)."
    [ "$(wide "$two" Width)x$(wide "$two" Height)" = "$((w * 2))x$((h * 2))" ] || stop "background@2x.png isn't twice as large as background.png."
    unpack "$zip"
    size=$(($(du -sm "$work/zip" | cut -f1) + 40))
    hdiutil create -quiet -size "${size}m" -fs HFS+ -volname "$name" -layout GPTSPUD "$work/open.dmg"
    mount "$work/open.dmg" "-readwrite"
    ditto "$work/zip/$name.app" "$mounted/$name.app"
    ln -s /Applications "$mounted/Applications"
    # One file for both kinds of screen.
    tiffutil -cathidpicheck "$pictures/background.png" "$pictures/background@2x.png" -out "$mounted/$picture" 2>/dev/null
    swift - "$mounted/$picture" <<'S'
import AppKit
let empty = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { _ in true }
exit(NSWorkspace.shared.setIcon(empty, forFile: CommandLine.arguments[1]) ? 0 : 1)
S
    /usr/bin/python3 -I "$here/dmg-window.py" write "$mounted" "$mounted/$picture" \
        $width $((height + bar)) $icon "$name.app=$app_x,$app_y" "Applications=$applications_at" "$picture=$app_x,$((app_y - icon / 2 - 10))"
    rm -rf "$mounted/.fseventsd" "$mounted/.Trashes"
    sync; unmount
    hdiutil convert -quiet "$work/open.dmg" -format ULFO -o "$work/done.dmg"
    mount "$work/done.dmg" "-readonly"; same_app; unmount
    mv "$work/done.dmg" "$out"
    echo "$out: $(stat -f %z "$out") bytes. Not signed yet.";;
finish)
    [ $# -ge 4 ] && [ $# != 5 ] && [ $# -le 7 ] || stop "dmg.sh finish <.dmg> <zip> <finished .dmg> [<key file> <key id> [<issuer>]]"
    [ ! -e "$4" ] || stop "$4 is already there."
    ours=$(security find-identity -v -p codesigning | sed -nE "s/.*\"(Developer ID Application: .*\($team\))\"/\1/p" | head -1)
    [ -n "$ours" ] || stop "Our Developer ID isn't on this Mac."
    if [ $# -ge 6 ]; then
        [ -f "$5" ] || stop "There is no key file $5."
        login=(--key "$5" --key-id "$6"); [ $# = 6 ] || login+=(--issuer "$7")
    else
        [ -t 0 ] || stop "Run this in Terminal, it asks for the Apple ID."
        read -rp "Apple ID of the developer account: " id; [ -n "$id" ] || stop "No Apple ID."
        login=(--apple-id "$id" --team-id "$team")
        echo "Next it asks for an app-specific password, made at account.apple.com. Not the normal one."
    fi
    unpack "$3"; mount "$2" "-readonly"; same_app; unmount
    copy=$work/copy.dmg; cp "$2" "$copy"
    codesign --sign "$ours" --identifier com.biskremer.tiptop.download --timestamp "$copy"
    xcrun notarytool submit "$copy" "${login[@]}" --wait --timeout 30m | tee "$work/answer" || stop "It didn't get through to Apple. Nothing has changed, run it again."
    grep -q "status: Accepted" "$work/answer" || stop "Apple didn't accept it. Nothing has changed."
    xcrun stapler staple -q "$copy"
    finished "$copy"
    mv "$copy" "$4"
    echo "Ready: $4, $(stat -f %z "$4") bytes. Nothing is uploaded.";;
check)
    [ $# = 3 ] || stop "dmg.sh check <.dmg> <zip>"
    unpack "$3"; mount "$2" "-readonly"; same_app; unmount
    finished "$2";;
*) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 1;;
esac
