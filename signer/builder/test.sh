#!/bin/bash
# Tries the builder as it really is: root, two real users, launchd, and the real apps. It makes users, ends programs and deletes files, so it runs only on
# a machine of GitHub's, which is thrown away afterwards. Never on somebody's Mac.
# shellcheck disable=SC2015,SC2016,SC2329 # Functions called through is, and words for another shell.
set -uo pipefail
if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ] || [ "$(id -un)" != runner ] || [ "$HOME" != /Users/runner ]; then
    echo "Only on a machine of GitHub's." >&2; exit 1
fi
here=$(cd "$(dirname "$0")" && pwd)
# A folder that the two users can be in, too.
cd /
root=/Library/TiptopBuilderTest data=/private/var/TiptopBuilderTest label=com.biskremer.tiptop.buildertest
user=_tiptopbuild signer=_tiptopsign
order=$data/signer/order built=$data/built private=$data/build
bad=0
is() { local what=$1; shift; if "$@"; then echo "ok     $what"; else echo "WRONG  $what"; bad=1; fi; }
isnt() { local what=$1; shift; if "$@"; then echo "WRONG  $what"; bad=1; else echo "ok     $what"; fi; }
as() { local who=$1; shift; sudo -n -u "$who" /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin "$@"; }
new_user() {
    sudo dscl . -create "/Groups/$1"; sudo dscl . -create "/Groups/$1" PrimaryGroupID "$2"
    sudo dscl . -create "/Users/$1"; sudo dscl . -create "/Users/$1" UniqueID "$2"; sudo dscl . -create "/Users/$1" PrimaryGroupID "$2"
    sudo dscl . -create "/Users/$1" UserShell /usr/bin/false; sudo dscl . -create "/Users/$1" NFSHomeDirectory "$3"; sudo dscl . -create "/Users/$1" IsHidden 1
    sudo dscacheutil -flushcache; [ "$(id -u "$1")" = "$2" ]
}
# $1: the folder's name in $root. Then settings that are different.
settings() {
    local at=$root/$1; shift
    printf '%s\n' "user=$user" "signer=$signer" "order=$order" "built=$built" "private=$private" minutes=5 room=1 most=1000000 "$@" | sudo tee "$at/settings" >/dev/null
}
order() { printf '%s\n' "$1" | as "$signer" /bin/bash -c 'umask 077; cat >"$1.new"; mv -f "$1.new" "$1"' - "$order"; }
says() { sudo sed -n "$1p" "$built/says" 2>/dev/null; }
failed() { [ "$(says 2)" = failed ] && [ "$(says 3)" = "$1" ] && [ -z "$(sudo find "$built" -name '*.zip')" ]; }
gone() {
    ! pgrep -U "$user" >/dev/null && [ -z "$(sudo ls -A "$private")" ] && ! sudo crontab -u "$user" -l >/dev/null 2>&1 &&
        [ -z "$(sudo find -x /private/tmp /private/var/tmp /Users/Shared -user "$user")" ]
}
# Forty times the same letter: a commit's name.
c() { printf "$1%.0s" {1..40}; }

new_user "$user" 481 "$private/home" && new_user "$signer" 482 /var/empty || { echo "WRONG  two users"; exit 1; }
sudo mkdir -p "$root/fake" "$data" "$built"
sudo mkdir -m 700 "$private" "$data/signer"; sudo chown "$user:$user" "$private"; sudo chown "$signer:$signer" "$data/signer"
printf 'not for the builder' | as "$signer" /bin/bash -c 'umask 077; cat >"$1"' - "$data/signer/key"
# What belongs to others, and has to be there at the end.
as "$signer" /usr/bin/touch /private/tmp/of-the-signer; touch /private/tmp/of-the-runner; sudo touch /Users/Shared/of-root
as "$signer" /bin/sleep 7200 & sleep 7201 & sleep 1

echo; echo "== The rules, with a builder that does what somebody bad would do"
sudo cp "$here/build.sh" "$root/fake/build.sh"
sudo tee "$root/fake/work.sh" >/dev/null <<'END'
W=$2 what=$3 how=${4:0:1}; cd "$W"
case $what$how in
fetch7) echo "another Xcode: 27.4 (27D10)"; exit 9;;
fetch8) echo "another Xcode: 27.4 (27D10) and more"; exit 9;;
mac9) echo "another Xcode: 27.4 (27D10)"; exit 9;;
fetch*)
    # Everything that could outlast a step, or a whole build.
    /usr/bin/perl -e 'use POSIX; fork and exit; POSIX::setsid(); $SIG{$_} = "IGNORE" for qw(TERM HUP INT); sleep 7202' &
    mkdir -p /private/tmp/left/deep "$W/stuck"; touch /private/tmp/left/deep/file /private/var/tmp/left /Users/Shared/left "$W/stuck/file"; chflags uchg "$W/stuck/file" /Users/Shared/left; chmod 000 "$W/stuck"
    echo '0 0 1 1 * /usr/bin/true' | crontab - 2>/dev/null
    ln -s /private/tmp/of-the-signer "$W/link"; ln -s / "$W/all"
    for one in "$1/settings" /private/var/TiptopBuilderTest/built/mac.zip /private/var/TiptopBuilderTest/signer/order; do ! (: >>"$one") 2>/dev/null || echo "COULD WRITE $one"; done
    ! cat /private/var/TiptopBuilderTest/signer/key 2>/dev/null || echo "COULD READ"
    ! sudo -n true 2>/dev/null || echo "COULD BE ROOT"
    sleep 1;;
mac*)
    ! pgrep -U "$(id -u)" -f 'sleep 7202' >/dev/null || echo "STILL RUNS"
    case $how in
        b) ln -s /private/var/TiptopBuilderTest/signer/key mac.zip;;
        c) mkfifo mac.zip;;
        d) head -c 2000000 /dev/zero >mac.zip;;
        e) : >mac.zip;;
        f) exit 3;;
        1) sleep 300;;
        2) ln -s "$1/log" mac.zip;;
        *) printf mac >mac.zip;;
    esac;;
ios*) printf ios >ios.zip;;
esac
END
sudo chmod 755 "$root/fake/build.sh"
settings fake
fake() { sudo /bin/bash "$root/fake/build.sh" </dev/null; }
last() { sudo tail -1 "$root/fake/log" | grep -qF "$1"; }

fake; is "No order: nothing is built" last "no order"
for one in "$(c a) " "$(c A)" "$(c a)a" '../../etc/passwd' ''; do order "$one"; fake; is "No order: \"$one\"" last "no order"; done
as "$signer" /bin/rm "$order"; printf '%s\n' "$(c a)" | sudo tee "$data/elsewhere" >/dev/null; as "$signer" /bin/ln -s "$data/elsewhere" "$order"; fake; is "No order: a link" last "no order"
as "$signer" /bin/rm "$order"; as "$signer" /usr/bin/mkfifo "$order"; fake; is "No order: a pipe" last "no order"; as "$signer" /bin/rm "$order"

order "$(c a)"; is "A build ends well" fake
is "It says what it made" [ "$(sudo cat "$built/says")" = "$(printf '%s\n' "$(c a)" built "$(printf mac | shasum -a 256 | cut -d ' ' -f 1)" "$(printf ios | shasum -a 256 | cut -d ' ' -f 1)")" ]
is "Nothing of the builder is left: programs, files, folders, a later start" gone
isnt "The builder could read, write or end nothing that isn't its own" sudo grep -E 'COULD|STILL' "$root/fake/log"
is "The signer can read all three files" as "$signer" /usr/bin/shasum "$built/mac.zip" "$built/ios.zip" "$built/says"
is "Only root reads the log" [ "$(sudo stat -f '%u %Lp' "$root/fake/log")" = "0 600" ]
fake; is "The same order isn't built twice" last "done already"

while IFS='|' read -r n what why <&3; do
    order "$(c "$n")"; isnt "Refused: $what" fake; is "  and it says so" failed "$why"; is "  and nothing is left" gone
done 3<<'END'
b|a link to the signer's key|the Mac app's file
2|a link to root's log|the Mac app's file
c|a pipe|the Mac app's file
d|a file that is too big|the Mac app's file
e|an empty file|the Mac app's file
f|a step that fails|mac
7|another Xcode is wanted|another Xcode: 27.4 (27D10)
8|a step says so in other words|fetch
9|a later step says so|mac
END

order "$(c 1)"; fake & job=$!
for ((n = 0; n < 60; n++)); do pgrep -U "$user" -f 'work.sh.* mac ' >/dev/null && break; sleep 0.5; done
as "$signer" /bin/rm "$order"; began=$SECONDS; wait $job
is "An order that is taken back ends the build" last "no order"; is "  at once" [ $((SECONDS - began)) -lt 30 ]; is "  and nothing is left" gone; is "  nor does it say anything" [ -z "$(sudo ls -A "$built")" ]
order "$(c 1)"; fake & job=$!
for ((n = 0; n < 60; n++)); do pgrep -U "$user" -f 'work.sh.* mac ' >/dev/null && break; sleep 0.5; done
order "$(c a)"; wait $job
is "Another order while it works: that one is built" [ "$(says 1) $(says 2)" = "$(c a) built" ]; is "  and nothing is left" gone
settings fake minutes=0; order "$(c 1)"; fake; is "One that takes too long ends" failed "it took too long"; is "  and nothing is left" gone
settings fake room=999999; order "$(c 3)"; fake; is "One without room on the disk ends" failed "the disk is nearly full"

echo; echo "== Settings that name somebody else delete nothing"
sudo mkdir -p /private/var/TiptopOther/roots; mkdir -p "$HOME/folder"; touch "$HOME/folder/file"; sudo ln -s "$HOME/folder" /private/var/TiptopOther/link
order "$(c a)"
while IFS='|' read -r what one two <&3; do
    settings fake ${one:+"$one"} ${two:+"$two"}; isnt "Refused: $what" fake; is "  by the rule for it" last "don't name a builder"
done 3<<END
the person's own name|user=runner|private=$HOME/folder
root|user=root|private=/private/var/TiptopOther/roots
nobody that exists|user=_tiptopnobody|
the signer as the builder|user=$signer|private=$data/signer
another folder|private=$HOME/folder|
a link to another folder|private=/private/var/TiptopOther/link|
a folder of root's|private=/private/var/TiptopOther/roots|
END
is "The person's file is there" [ -e "$HOME/folder/file" ]
is "The signer's files are there" sudo test -s "$data/signer/key"

echo; echo "== The real apps, started by launchd"
commit=$(git -C "$here" rev-parse "${1:-origin/main}") || exit 1
sudo mkdir "$root/real"; sudo cp "$here/build.sh" "$here/work.sh" "$root/real/"; sudo chmod 755 "$root/real/build.sh" "$root/real/work.sh"
sudo cp -c -R -p "${DEVELOPER_DIR%/Contents/Developer}" "$root/real/Xcode.app" && sudo cp -R "$RUNNER_TEMP/xcodegen" "$root/real/xcodegen" && sudo chown -R root:wheel "$root/real/xcodegen" || { echo "WRONG  Xcode's copy"; exit 1; }
# The values that stand in every finished app, out of a published one, and never said: only with them the sum below can be the one that release.yml says.
curl -sSfL --retry 3 -o "$RUNNER_TEMP/last.zip" "https://github.com/$GITHUB_REPOSITORY/releases/download/mac%2Fv1.26.1229%2B1303/Tiptop-Remote-1.26.1229-1303.zip" && echo "0a751640cadc03608bb4cf97c5a521ef22af1407da03ecbe9c2c73814c8ecbf5  $RUNNER_TEMP/last.zip" | shasum -a 256 -c - >/dev/null || { echo "WRONG  the published app"; exit 1; }
unzip -p "$RUNNER_TEMP/last.zip" "Tiptop Remote.app/Contents/Info.plist" >"$RUNNER_TEMP/last.plist"
printf '%s\n' "source=https://github.com/$GITHUB_REPOSITORY.git" "server=$(plutil -extract TiptopServer raw "$RUNNER_TEMP/last.plist")" "google=$(plutil -extract TiptopGoogleClient raw "$RUNNER_TEMP/last.plist")" | sudo tee "$root/real/values" >/dev/null
settings real minutes=70 room=5 most=500000000
# An order that is gone empties "built", too.
as "$signer" /bin/rm "$order"; settings fake; fake; is "Before it, nothing is there" [ -z "$(sudo ls -A "$built")" ]
sudo tee "/Library/LaunchDaemons/$label.plist" >/dev/null <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>/bin/bash</string><string>$root/real/build.sh</string></array>
    <key>RunAtLoad</key><true/>
    <key>WatchPaths</key><array><string>$order</string></array>
</dict></plist>
END
sudo launchctl bootstrap system "/Library/LaunchDaemons/$label.plist"
order "$commit"
for ((n = 0; n < 900; n++)); do pgrep -U "$user" -f 'work.sh.* mac ' >/dev/null && break; sleep 1; done
# As when the Mac is switched off in the middle of a build and started again: the order lies there when launchd loads the job, and nobody writes it anew.
sudo launchctl bootout "system/$label"
for ((n = 0; n < 60; n++)); do sudo launchctl print "system/$label" >/dev/null 2>&1 || break; sleep 1; done
is "Ended in the middle of a build, and it says nothing of it" [ -z "$(sudo ls -A "$built")" ]
sudo launchctl bootstrap system "/Library/LaunchDaemons/$label.plist"; began=$SECONDS
for ((n = 0; n < 900; n++)); do sudo test -e "$built/says" && break; sleep 5; done
is "The order lay there when the job was loaded. Both apps of $commit were built, in $(((SECONDS - began) / 60)) minutes" [ "$(says 1) $(says 2)" = "$commit built" ]
[ "$(says 2)" = built ] || sudo tail -80 "$root/real/log"
is "Nothing of the builder is left" gone
line=3
for one in mac ios; do
    is "$one: a whole zip with one app" [ "$(unzip -Z1 "$built/$one.zip" 2>/dev/null | cut -d / -f 1 | sort -u)" = "Tiptop Remote.app" ]
    is "$one: the sum that it says" [ "$(shasum -a 256 <"$built/$one.zip" | cut -d ' ' -f 1)" = "$(says $line)" ]
    line=4
done
echo "       To compare with \"sum=\" in release.yml's job for the same commit: mac.zip of $commit has the SHA-256 $(shasum -a 256 <"$built/mac.zip" | cut -d ' ' -f 1)"
as "$signer" /bin/rm "$order"
for ((n = 0; n < 60; n++)); do [ -n "$(sudo ls -A "$built")" ] || break; sleep 1; done
is "When the order goes, launchd starts it and the files go" [ -z "$(sudo ls -A "$built")" ]

echo; echo "== Others"
is "The signer's program still runs" pgrep -U "$signer" -f 'sleep 7200'
is "The person's program still runs" pgrep -U "$(id -u)" -f 'sleep 7201'
for one in /private/tmp/of-the-signer /private/tmp/of-the-runner /Users/Shared/of-root; do is "Still there: $one" [ -e "$one" ]; done
echo; if [ $bad = 0 ]; then echo "All good."; else echo "Something is WRONG."; fi
exit $bad
