#!/bin/bash
# Tries steps.sh as it really is, the very lines that the setup has in it: it brings the builder, lets it show that it works, and takes it away, with root, real users, launchd, Apple's Xcode and the real apps.
# It makes users, ends programs and deletes files, so it runs only on a machine of GitHub's, which is thrown away afterwards. Never on somebody's Mac.
# $1: the commit for the trial. $2: one that can't be built here.
# shellcheck disable=SC2015,SC2016,SC2024,SC2329 # Functions called through is, words for eval, and files of this user that root writes into.
set -uo pipefail
if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ] || [ "$(id -un)" != runner ] || [ "$HOME" != /Users/runner ]; then
    echo "Only on a machine of GitHub's." >&2; exit 1
fi
good=$1 broken=$2; cd "$(dirname "$0")/.." || exit 1
bad=0
is() { local what=$1; shift; if "$@"; then echo "ok     $what"; else echo "WRONG  $what"; bad=1; fi; }
made=$(mktemp -d)
# Two values of ours stand in every finished app. They are read from a published one, and never said.
last=Tiptop-Remote-1.26.1229-1303.zip
curl -sSfL --retry 3 -o "$made/last.zip" "https://github.com/$GITHUB_REPOSITORY/releases/download/mac%2Fv1.26.1229%2B1303/$last" && echo "0a751640cadc03608bb4cf97c5a521ef22af1407da03ecbe9c2c73814c8ecbf5  $made/last.zip" | shasum -a 256 -c - >/dev/null || { echo "WRONG  the published app"; exit 1; }
# steps.sh with everything filled in as make.sh does it. In front stands what the setup has for it, and behind it one word for each step.
for one in "good $good" "bad $broken"; do
    python3 -I - "$made/last.zip" "$RUNNER_TEMP/xcodegen.zip" "${one#* }" "$made/${one% *}.sh" "$GITHUB_REPOSITORY" <<'END' || exit 1
import hashlib, plistlib, re, shlex, sys, zipfile
last, xcodegen, commit, to, repo = sys.argv[1:]
info = plistlib.loads(zipfile.ZipFile(last).read("Tiptop Remote.app/Contents/Info.plist"))
steps = re.sub(r"^@FILE (.+)@$", lambda m: open(m[1]).read().rstrip("\n"), open("builder/steps.sh").read(), flags=re.M)
for old, new in (("@SERVER@", info["TiptopServer"]), ("@GOOGLE@", info["TiptopGoogleClient"])):
    assert old in steps, old
    steps = steps.replace(old, new)
front = f"""#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
cd /; umask 022
user=_tiptopsigner private=/private/var/TiptopSigner clt=/Library/Developer/CommandLineTools
owner=$SUDO_UID owner_name=$(id -un "$SUDO_UID") source_repo={shlex.quote(repo)}
xcodegen={shlex.quote(xcodegen)} xcodegen_sum={hashlib.sha256(open(xcodegen, "rb").read()).hexdigest()} trial={commit} trying=
busy=/private/var/run/tiptop-builder-try; rm -rf /private/var/run/tiptop-builder-try; mkdir "$busy"; echo $$ >"$busy/who"
say() {{ echo; echo "== $1"; }}
stop() {{ echo "STOPPED: $1" >&2; exit 1; }}
leave() {{ echo "It ended here."; exit 1; }}
finish() {{ local code=$?; trap '' INT TERM HUP; set +e; builder_ends; rm -rf /private/var/run/tiptop-builder-try; exit $code; }}
trap finish EXIT
trap leave INT TERM HUP
"""
# The signer's place as the setup makes it, without keys.
behind = """
case "${1:-}" in
    signer) a_user "$user" "Tiptop signer" "$private"; mkdir -m 700 "$private"; chown "$user:$user" "$private"; as_it /bin/bash -c 'umask 077; mkdir "$1/tmp" "$1/state"; echo key >"$1/app.key"' - "$private" </dev/null;;
    builder) the_builder;;
    order) printf '%s\\n' "$trial" | as_it /bin/bash -c 'umask 077; cat >"$1.new" && mv -f "$1.new" "$1"' - "$private/order/commit";;
    is) builder_works && builder_is_this && launchctl print "system/$builder_label" >/dev/null || exit 1;;
    goes) builder_goes; no_builder || exit 1;;
    none) no_builder || exit 1;;
    *) exit 1;;
esac
"""
open(to, "w").write(front + steps + behind)
END
done
setup() { sudo /bin/bash "$made/$1.sh" "$2" </dev/null 2>&1; }
says() { grep -qF "$1" "$made/said" || { cat "$made/said"; return 1; }; }
place=/Library/TiptopBuilder data=/private/var/TiptopBuilder private=/private/var/TiptopSigner who=_tiptopbuilder
# On the owner's Mac it is root's, from the App Store. Here it has another name, and may be somebody else's.
xcode=$(cd -P "${DEVELOPER_DIR%/Contents/Developer}" && pwd) || exit 1
[ "$xcode" = /Applications/Xcode.app ] || { sudo rm -rf /Applications/Xcode.app; sudo mv "$xcode" /Applications/Xcode.app; }; sudo chown -R root:wheel /Applications/Xcode.app; sudo chmod go-w /Applications/Xcode.app
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
mkdir -p "$HOME/Downloads"
sleep 7301 & others=$!
builds() { local n; for ((n = 0; n < 600; n++)); do pgrep -U "$who" -f 'work.sh.* mac ' >/dev/null && return 0; sleep 1; done; return 1; }
gone() { setup good none && ! id "$who" >/dev/null 2>&1 && ! pgrep -f "$place/work.sh" >/dev/null && ! sudo ls -d "$place" "$data" "$private/order" >/dev/null 2>&1; }
idle() { [ -z "$(sudo ls -A "$data/built")" ] && [ -z "$(sudo ls -A "$data/build")" ] && ! sudo test -e "$private/order/commit"; }

is "A signer, without keys" setup good signer
is "No builder before" gone
began=$SECONDS; setup good builder >"$made/said"; is "The builder comes, builds $good and stays, in $(((SECONDS - began) / 60)) minutes" says "The builder works."
is "It is there as the file says" setup good is
is "Nothing is left of the trial" idle
is "Its user is hidden, without a sign-in, and has a number of ours" eval '[[ $(id -u $who) =~ ^4[6-9][0-9]$ ]] && [ "$(dscl . -read /Users/$who UserShell IsHidden | tr "\n" " ")" = "IsHidden: 1 UserShell: /usr/bin/false " ]'
is "Only root can change its programs" [ -z "$(sudo find -x "$place" -maxdepth 1 \( ! -user root -o -perm +022 \) ! -type l)" ]
setup good builder >"$made/said"; is "The same once more builds nothing" says "It is there already."
setup bad builder >"$made/said"; is "Another file, and the same builder: it stays" says "It is there already."

is "It gets an order" setup good order; is "  and builds" builds
is "It goes in the middle of a build" setup good goes; is "  with everything" gone
setup bad builder >"$made/said"; is "One that can't be built: the builder goes again" says "The builder doesn't work here, so it is gone again."; is "  with everything" gone

sudo /bin/bash "$made/good.sh" builder </dev/null >"$made/said" 2>&1 & builds
sudo /bin/bash -c 'kill -TERM "$(cat /private/var/run/tiptop-builder-try/who)"'; wait $!
is "The setup is ended in the middle of the trial" says "It ended here."; is "  and the builder goes" gone

sudo /bin/bash "$made/good.sh" builder </dev/null >"$made/said" 2>&1 & builds
sudo /bin/bash -c 'kill -KILL "$(cat /private/var/run/tiptop-builder-try/who)"'; wait $! 2>/dev/null
is "Killed there, a builder is left that never showed that it works" sudo test -d "$place" -a ! -e "$place/works"
setup good builder >"$made/said"; is "  the next start makes a new one" says "The builder works."; is "  which is as the file says" setup good is
is "Taken away at the end" setup good goes; is "  with everything" gone
is "The signer's file is there" sudo test -s "$private/app.key"; is "The person's program still runs" kill -0 "$others"; is "Xcode is there" /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -version
kill "$others"
echo; if [ $bad = 0 ]; then echo "All good."; else echo "Something is WRONG."; fi
exit $bad
