# How the setup brings the builder to a Mac, lets it show that it works, and takes it away. Part of setup/setup.sh, which has these lines in it word for word. setup-test.sh tries them.
# Whoever uses this has: user, private (the signer's user and folder), owner, owner_name, clt, busy (a closed folder), source_repo, xcodegen, xcodegen_sum, trial (a commit), trying= and the functions say, stop and leave.

# The builder: a user of its own, without any key. Its programs and Xcode, which only root can change. What it makes: only root writes there, except for its own closed folder.
builder_user=_tiptopbuilder builder_label=com.biskremer.tiptop.builder builder_place=/Library/TiptopBuilder builder_data=/private/var/TiptopBuilder builder_plist=/Library/LaunchDaemons/com.biskremer.tiptop.builder.plist
xcode=/Applications/Xcode.app

# What the owner's user may do, is done as that user: whatever lies in Downloads, root never follows it.
as_owner() { sudo -n -u "#$owner" /usr/bin/env -i PATH="$PATH" HOME="/Users/$owner_name" "$@"; }
as_it() { sudo -n -u "$user" /usr/bin/env -i PATH="$PATH" HOME="$private/state" TMPDIR="$private/tmp" DEVELOPER_DIR="$clt" "$@"; }
is_there() { dscl . -read "$1" RecordName >/dev/null 2>&1; }
number_of_user() { { dscl . -read "/Users/${1:-$user}" UniqueID 2>/dev/null || true; } | awk '{ print $2 }'; }
is_ours() { [[ $1 =~ ^4[6-9][0-9]$ ]]; }
plain() { tr -cd '\11\12\40-\176'; }
# Brings a file from a folder in which the owner's programs can change everything, even put a link to one of the signer's keys there. So it is read as the owner, who can't open those.
# Nobody else can read it before it is compared, and nothing of a wrong one stays. $1: from. $2: to, in a folder that only root can change. $3: its sum. $4: who may use it. $5: its name.
from_owner() {
    rm -f "$2.new"
    (umask 077; as_owner /bin/cat "$1" </dev/null >"$2.new") || { rm -f "$2.new"; stop "$5 is missing beside this file, or it can't be read. Nothing else was changed. Tell the CTO."; }
    [ "$(sum_of "$2.new")" = "$3" ] || { rm -f "$2.new"; stop "$5 isn't the one that was looked at. Nothing else was changed. Tell the CTO."; }
    chown root:wheel "$2.new"; chmod "$4" "$2.new"; mv "$2.new" "$2"
}
# Everything that belongs to a number, in the places where macOS keeps things for a user. $1: the number.
belongs_to() { find -x /Library /private/var /private/tmp /Users/Shared -user "$1" -prune -print 2>/dev/null || true; }
free_number() {
    local taken n
    taken=" $( { dscl . -list /Users UniqueID; dscl . -list /Groups PrimaryGroupID; } | awk '{ print $2 }' | tr '\n' ' ') "
    for ((n = 499; n >= 460; n--)); do case "$taken" in *" $n "*) ;; *) [ -n "$(belongs_to $n)" ] || { echo $n; return; };; esac; done
    return 1
}
sum_of() { shasum -a 256 "$1" 2>/dev/null | awk '{ print $1 }'; }
# $1: its name. $2: what it is called. $3: its folder. Nobody signs in to it.
a_user() {
    local number
    number=$(number_of_user "$1"); [ -n "$number" ] || number=$(free_number) || stop "There is no free number for a user."
    is_ours "$number" || stop "There is another user with the name $1."
    is_there "/Groups/$1" || dscl . -create "/Groups/$1"
    dscl . -create "/Groups/$1" PrimaryGroupID "$number"
    dscl . -create "/Groups/$1" Password '*'
    is_there "/Users/$1" || dscl . -create "/Users/$1"
    dscl . -create "/Users/$1" UniqueID "$number"
    dscl . -create "/Users/$1" PrimaryGroupID "$number"
    dscl . -create "/Users/$1" RealName "$2"
    dscl . -create "/Users/$1" UserShell /usr/bin/false
    dscl . -create "/Users/$1" NFSHomeDirectory "$3"
    dscl . -create "/Users/$1" Password '*'
    dscl . -create "/Users/$1" IsHidden 1
    dscacheutil -flushcache
    [ "$(id -u "$1")" = "$number" ] || stop "macOS doesn't know the new user."
}

builder_works() { [ -e "$builder_place/works" ]; }
builder_stops() {
    local n
    launchctl bootout "system/$builder_label" 2>/dev/null || true
    for ((n = 0; n < 30; n++)); do launchctl print "system/$builder_label" >/dev/null 2>&1 || return 0; sleep 1; done
    return 1
}
# One step that fails doesn't keep the others from being done. no_builder says whether something is left.
builder_goes() {
    local number n
    trying=
    builder_stops || true
    rm -f /Library/LaunchDaemons/com.biskremer.tiptop.builder.plist
    number=$(number_of_user "$builder_user")
    if [ -n "$number" ] && is_ours "$number"; then
        launchctl bootout "user/$number" 2>/dev/null || true
        for n in 1 2 3 4 5; do pkill -KILL -U "$number" || break; sleep 1; done
        dscl . -delete "/Users/$builder_user" || true
        ! is_there "/Groups/$builder_user" || dscl . -delete "/Groups/$builder_user" || true
        dscacheutil -flushcache
    fi
    rm -rf /Library/TiptopBuilder || true
    rm -rf /private/var/TiptopBuilder || true
    ! is_there "/Users/$user" || as_it /bin/rm -rf "/private/var/TiptopSigner/order" </dev/null || true
}
no_builder() {
    ! is_there "/Users/$builder_user" && ! is_there "/Groups/$builder_user" && [ ! -e "$builder_place" ] && [ ! -L "$builder_place" ] && [ ! -e "$builder_data" ] && [ ! -L "$builder_data" ] &&
        [ ! -e "$builder_plist" ] && [ ! -L "$builder_plist" ] && ! launchctl print "system/$builder_label" >/dev/null 2>&1
}
xcode_is_apples() { codesign --verify -R='anchor apple generic and identifier "com.apple.dt.Xcode" and (certificate leaf[field.1.2.840.113635.100.6.1.9] exists or certificate leaf[subject.OU] = "59GAB85EFG")' "$1" 2>/dev/null; }
# Its two programs, what they have to know, and launchd's file, into the folder $1. The values are as in release.yml, and everybody can read them in the finished apps.
builder_files() {
cat >"$1/build.sh" <<'END_OF_BUILD_SH'
@FILE builder/build.sh@
END_OF_BUILD_SH
cat >"$1/work.sh" <<'END_OF_WORK_SH'
@FILE builder/work.sh@
END_OF_WORK_SH
printf '%s\n' "user=$builder_user" "signer=$user" "order=$private/order/commit" "built=$builder_data/built" "private=$builder_data/build" minutes=40 room=10 most=500000000 >"$1/settings"
printf '%s\n' "source=https://github.com/$source_repo.git" server=@SERVER@ google=@GOOGLE@ >"$1/values"
# It also looks when the Mac starts, because a restart can come in the middle of a build.
cat >"$1/job.plist" <<END_OF_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>Label</key><string>$builder_label</string>
    <key>ProgramArguments</key><array><string>/bin/bash</string><string>$builder_place/build.sh</string></array>
    <key>RunAtLoad</key><true/>
    <key>WatchPaths</key><array><string>$private/order/commit</string></array>
</dict></plist>
END_OF_PLIST
}
# The same files as this one brings, and the same Xcode as the owner has.
builder_is_this() {
    local one
    mkdir -p "$busy/builder" && builder_files "$busy/builder" || return 1
    for one in build.sh work.sh settings values job.plist; do cmp -s "$busy/builder/$one" "$builder_place/$one" || return 1; done
    cmp -s "$busy/builder/job.plist" "$builder_plist" && cmp -s "$xcode/Contents/version.plist" "$builder_place/Xcode.app/Contents/version.plist"
}
# Runs in a shell of its own, so that "stop" in it ends only this.
builder_comes() {
    local one
    for one in "$builder_place" "$builder_data" "$builder_plist"; do [ ! -e "$one" ] && [ ! -L "$one" ] || { echo "Something else is there under the builder's name."; return 1; }; done
    [ "$(stat -L -f %u "$xcode")" = 0 ] && [ -z "$(find "$xcode" -maxdepth 0 -perm +022)" ] || { echo "Xcode isn't there, or not only root can change it."; return 1; }
    mkdir -m 700 "$builder_place" || return 1
    # A copy of its own takes no room, and the owner's next Xcode changes nothing under a build.
    cp -cRp "$xcode" "$builder_place/Xcode.app" && xcode_is_apples "$builder_place/Xcode.app" || { echo "The copy of Xcode isn't as Apple made it."; return 1; }
    from_owner "$xcodegen" "$builder_place/xcodegen.zip" "$xcodegen_sum" 600 "xcodegen"
    /usr/bin/ditto -x -k "$builder_place/xcodegen.zip" "$builder_place" && rm "$builder_place/xcodegen.zip" && [ -x "$builder_place/xcodegen/bin/xcodegen" ] || return 1
    builder_files "$builder_place" || return 1
    chown -R root:wheel "$builder_place/xcodegen" "$builder_place"/{build.sh,work.sh,settings,values,job.plist} && chmod -R go-w "$builder_place/xcodegen" && chmod 644 "$builder_place"/{build.sh,work.sh,settings,values,job.plist} || return 1
    a_user "$builder_user" "Tiptop builder" "$builder_data/build/home"
    mkdir -m 755 "$builder_data" && mkdir -m 755 "$builder_data/built" && mkdir -m 700 "$builder_data/build" && chown "$builder_user:$builder_user" "$builder_data/build" && chmod -N "$builder_data" "$builder_data"/* || return 1
    tmutil addexclusion "$builder_data" >/dev/null 2>&1 || true
    as_it /bin/bash -c 'umask 077; rm -rf "$1/order" && mkdir "$1/order"' - "$private" </dev/null || return 1
    chmod 755 "$builder_place" || return 1
    ! sudo -n -u "$builder_user" /bin/ls "$private" >/dev/null 2>&1 </dev/null || { echo "The builder can look into the signer's folder."; return 1; }
    cp "$builder_place/job.plist" "$builder_plist" && chown root:wheel "$builder_plist" && chmod 644 "$builder_plist" && launchctl enable "system/$builder_label" && launchctl bootstrap system "$builder_plist"
}
# How often it looks, every five seconds: some minutes more than the builder gives itself.
builder_looks=540
# One order as the signer gives it. $1: the commit.
builder_builds() {
    local n says
    printf '%s\n' "$1" | as_it /bin/bash -c 'umask 077; cat >"$1.new" && mv -f "$1.new" "$1"' - "$private/order/commit" || return 1
    for ((n = 1; n <= builder_looks; n++)); do
        sleep 5
        if says=$(head -2 "$builder_data/built/says" 2>/dev/null) && [ -n "$says" ]; then break; fi
        [ $((n % 24)) != 0 ] || echo "It still builds."
    done
    [ "$says" = "$1"$'\n'built ] || { echo "It said: $(sed -n '2,3p' "$builder_data/built/says" 2>/dev/null | plain | tr '\n' ' ')"; return 1; }
    # As the signer will read it.
    for n in "mac 3" "ios 4"; do [ "$(as_it /usr/bin/shasum -a 256 "$builder_data/built/${n% *}.zip" </dev/null | cut -d ' ' -f 1)" = "$(sed -n "${n#* }p" "$builder_data/built/says")" ] || { echo "The signer can't read what it made."; return 1; }; done
    # Without an order everything goes again.
    as_it /bin/rm -f "/private/var/TiptopSigner/order/commit" </dev/null
    for ((n = 0; n < 60; n++)); do [ -n "$(ls -A "$builder_data/built")" ] || return 0; sleep 1; done
    echo "It doesn't clean up."; return 1
}
# Comes before the signer's new program, and nothing waits for it: whatever fails here, it is taken away again, and GitHub builds as before.
the_builder() {
    say "A builder on this Mac"
    local room
    if builder_works && builder_is_this; then
        launchctl print "system/$builder_label" >/dev/null 2>&1 || launchctl bootstrap system "$builder_plist" || echo "The builder doesn't start. GitHub builds as before. Tell the CTO."
        echo "It is there already."; return
    fi
    # An older one, or one that was broken off. Its settings go from the signer with the next step.
    if ! no_builder; then builder_goes; no_builder || { echo "Something of an older builder is still there. GitHub builds as before. Tell the CTO."; return; }; fi
    room=$(df -g /private/var | awk 'NR == 2 { print $4 }')
    [ "$room" -ge 20 ] || { echo "It needs 20 GB, and $room GB are free. So there is no builder now, and GitHub builds as before. Free some space, then start the same line again."; return; }
    echo "It builds Tiptop once, to show that it can. Nobody gets that one. It takes about six minutes, and the Mac is slower meanwhile."
    trying=yes
    if (trap - EXIT; builder_comes) && builder_builds "$trial"; then
        : >"$builder_place/works"; trying=
        echo "The builder works."
        return
    fi
    echo "Its last words, for the CTO:"; tail -15 "$builder_place/log" 2>/dev/null | plain || true
    builder_goes
    if no_builder; then echo "The builder doesn't work here, so it is gone again. Everything else goes on, and GitHub builds as before. Tell the CTO."; else echo "The builder doesn't work here, and something of it is left. It gets no orders, and GitHub builds as before. Tell the CTO."; fi
}
# Whatever ends the setup: a builder that hasn't shown that it works goes again.
builder_ends() { if [ -n "$trying" ]; then builder_goes; no_builder || echo "Something of the builder is still there. It gets no orders. Start the same line again, or tell the CTO."; fi; }
