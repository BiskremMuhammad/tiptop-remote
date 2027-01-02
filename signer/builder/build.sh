#!/bin/bash
# Builds one commit on this Mac, for the signer. Root's: launchd starts it when the signer's order changes, and nobody else can.
# It reads nothing from the order but 40 letters. A user of its own, without any key and without a way to the signer, first fetches and then builds without
# network. Before, between and after, everything of that user is ended, and its folders are emptied before and after. What it made is a stranger's file: copied as plain bytes.
# In "built" the signer then finds mac.zip, ios.zip and last of all "says": the commit, "built" and both sums, or "failed" and where.
# No order, another order, too slow or too little room: it ends. The signer takes GitHub's build then, as before.
set -uo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
cd /; umask 022
here=$(cd "$(dirname "$0")" && pwd)
# user, signer: their names. order, built, private: see above. minutes, room (in GB), most (in bytes, for one file).
# shellcheck source=/dev/null
. "$here/settings"
: "${user:?}" "${signer:?}" "${order:?}" "${built:?}" "${private:?}" "${minutes:?}" "${room:?}" "${most:?}"
log=$here/log; : >"$log"; chmod 600 "$log"
note() { echo "$(date -u +%FT%TZ) $1" >>"$log"; }
as_it() { sudo -n -u "$user" /usr/bin/env -i PATH="$PATH" HOME="$private/home" "$@" </dev/null; }
# The signer could be fooled too, so its file is read with its own rights, and never for long.
ordered() {
    # shellcheck disable=SC2016 # Perl reads these.
    sudo -n -u "$signer" /usr/bin/env -i /usr/bin/perl -e 'use Fcntl; alarm 5; sysopen(F, $ARGV[0], O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit 1; -f F or exit 1; sysread(F, $x, 42); $x =~ /\A([0-9a-f]{40})\n?\z/ or exit 1; print $1' "$order" 2>/dev/null </dev/null
}
end_all() {
    local n
    launchctl bootout "user/$(id -u "$user")" 2>/dev/null
    for ((n = 0; n < 10; n++)); do pgrep -U "$user" >/dev/null || return 0; pkill -KILL -U "$user"; sleep 0.5; done
    ! pgrep -U "$user" >/dev/null
}
# Everything that it could have left somewhere, also what would start by itself later.
empty() {
    end_all || return 1
    crontab -u "$user" -r 2>/dev/null
    local one
    find -x /private/tmp /private/var/tmp /private/var/folders /private/var/at /Users/Shared -user "$user" -prune -print 2>/dev/null | while IFS= read -r one; do
        # macOS protects the folder itself that it made for each user. What is in it can go.
        chflags -R -P nouchg "$one" 2>/dev/null
        case $one in /private/var/folders/*/*) find -x "$one" -mindepth 2 -delete 2>/dev/null;; *) find -x "$one" -delete 2>/dev/null;; esac
    done
    chflags -R -P nouchg "$private" 2>/dev/null
    find -x "$private" -mindepth 1 -delete && [ -z "$(ls -A "$private")" ]
}
says() { # Last, and whole: as long as it isn't there, nothing is.
    printf '%s\n' "$commit" "$@" >"$built/new" && chmod 644 "$built/new" && mv -f "$built/new" "$built/says"
}
# The order may have changed or gone while this worked, and launchd doesn't say so again. Then it starts over: it builds the new one, or empties "built".
over() { [ "$(ordered)" = "$commit" ] || exec /bin/bash "$here/build.sh"; }
fails() { note "failed: $1"; empty || note "the builder's folder isn't empty"; rm -f "${built:?}"/*.zip; says failed "$1"; over; exit 1; }
# One step of the user's, as long as the order stands. $1: its name.
step() {
    local job why=
    note "$1"
    as_it nice -n 15 /bin/bash "$here/work.sh" "$here" "$private" "$1" "$commit" >>"$log" 2>&1 & job=$!
    while kill -0 "$job" 2>/dev/null; do
        if [ "$(ordered)" != "$commit" ]; then why="the order was taken back"
        elif [ $SECONDS -gt $((minutes * 60)) ]; then why="it took too long"
        elif [ "$(df -g "$private" | awk 'NR == 2 { print $4 }')" -lt "$room" ]; then why="the disk is nearly full"
        elif [ "$(stat -f %z "$log")" -gt 20000000 ]; then why="it says too much"; fi
        [ -z "$why" ] || { end_all; wait "$job" 2>/dev/null; fails "$why"; }
        sleep 1
    done
    wait "$job" || { [ "$? $1" = "9 fetch" ] && why=$(tail -1 "$log" | grep -xE 'another Xcode: [0-9.]{1,12} \([0-9A-Za-z]{1,12}\)'); fails "${why:-$1}"; }
    # Nothing of one step goes on into the next, which has other rights.
    end_all || fails "something of \"$1\" can't be ended"
}
# $1: mac or ios. Read with the user's own rights, so that a link leads nowhere that it couldn't read itself.
collect() {
    # shellcheck disable=SC2016
    as_it /usr/bin/perl -e 'use Fcntl; alarm 120; sysopen(F, $ARGV[0], O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit 1; -f F or exit 1; $left = $ARGV[1]; while ($n = sysread(F, $x, 1 << 20)) { ($left -= $n) >= 0 or exit 1; print $x or exit 1 } exit(defined $n && $left < $ARGV[1] ? 0 : 1)' \
        "$private/$1.zip" "$most" >"$built/$1.zip" 2>>"$log"
}

[ "$(id -u)" = 0 ] || { echo "Only launchd starts this, as root." >&2; exit 1; }
# Everything of this user is ended and deleted. So it has to be one of its own: hidden, without a sign-in, and with its folder in the one place for it.
safe() {
    [[ $(id -u "$user" 2>/dev/null) =~ ^4[0-9][0-9]$ ]] && [ "$user" != "$signer" ] && [ "$(dscl . -read "/Users/$user" UserShell 2>/dev/null)" = "UserShell: /usr/bin/false" ] || return 1
    [[ $private =~ ^/private/var/Tiptop[A-Za-z]+/[a-z]+$ ]] && [ ! -L "${private%/*}" ] && [ ! -L "$private" ] && [ "$(stat -f '%Su %HT' "$private")" = "$user Directory" ] || return 1
    [ "$(stat -f '%u %HT' "${private%/*}")" = "0 Directory" ] && [ "$(stat -f '%u %HT' "$built")" = "0 Directory" ]
}
safe || { note "the settings don't name a builder of its own"; exit 1; }
# One at a time. launchd never starts a second one, and the lock goes with this program.
commit=$(ordered) || { rm -f "${built:?}"/*; empty || note "the builder's folder isn't empty"; note "no order"; [ -z "$(ordered)" ] || exec /bin/bash "$here/build.sh"; exit 0; }
# launchd looks at the folder, so it also comes when nothing is new.
if [ "$(head -1 "$built/says" 2>/dev/null)" = "$commit" ]; then note "done already"; exit 0; fi
rm -f "${built:?}"/*
empty || fails "the builder's folder isn't empty"
sudo -n -u "$user" /bin/mkdir -m 700 "$private/home" "$private/tmp" || fails "no folder"
step fetch
step mac
step ios
collect mac || fails "the Mac app's file"
collect ios || fails "the iPhone app's file"
empty || fails "the builder's folder isn't empty"
chmod 644 "${built:?}"/*.zip
[ "$(ordered)" = "$commit" ] || fails "the order was taken back"
says built "$(shasum -a 256 "$built/mac.zip" | cut -d ' ' -f 1)" "$(shasum -a 256 "$built/ios.zip" | cut -d ' ' -f 1)"
note "built in $SECONDS seconds"
over
