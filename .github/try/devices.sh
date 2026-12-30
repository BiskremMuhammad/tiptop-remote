# The update hint in Help and the dot, with the demo's pretend answers. OUT: where to.
P=com.biskremer.tiptop; failed=0
adb() { timeout 600 "$ANDROID_HOME/platform-tools/adb" -s emulator-5554 "$@" < /dev/null; }
names() { adb shell rm -f /data/local/tmp/u.xml; adb shell uiautomator dump /data/local/tmp/u.xml > /dev/null 2>&1; adb shell cat /data/local/tmp/u.xml 2> /dev/null | tr '>' '\n'; }
said() { names | grep -oE '(text|content-desc)="[^"]+"' | sort -u | tr '\n' ' ' | cut -c1-700; echo; }
bad() { echo "BAD: $1"; failed=1; }
has() { names | grep -qF "\"$1\"" && echo "there: $1" || bad "not there: $1. There is: $(said)"; }
hasnt() { names | grep -qF "\"$1\"" && bad "there, but shouldn't be: $1" || echo "rightly not there: $1"; }
tapon() {
  local b; b=$(names | grep -E "(text|content-desc)=\"$1\"" | head -1 | sed -nE 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]".*/\1 \2 \3 \4/p')
  [ -n "$b" ] || { bad "nothing to tap: $1. There is: $(said)"; return 1; }
  set -- $b; adb shell input tap $((($1+$3)/2)) $((($2+$4)/2)); sleep 3
}
shot() { sleep 1; adb exec-out screencap -p > "$OUT/$1.png"; echo "$1 $(stat -c %s "$OUT/$1.png")"; }
both() { for n in no yes; do adb shell cmd uimode night $n > /dev/null; sleep 3; shot "$1-$([ $n = no ] && echo light || echo dark)"; done; adb shell cmd uimode night no > /dev/null; sleep 3; }
start() { adb shell am start -S -W -n $P/.MainActivity --es pictures 1 --es demo 1 "$@" | grep Status; sleep 6; }

( "$ANDROID_HOME/emulator/emulator" -avd try -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot -no-metrics -gpu swiftshader_indirect -feature -Vulkan -memory 4096 -cores 4 >> "$OUT/emulator.txt" 2>&1; echo "The emulator ended with $?" ) &
for _ in $(seq 120); do [ "$(adb shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ] && break; sleep 2; done; sleep 20
adb shell svc power stayon true
APK=$(dirname "$(find "$HOME" "$PWD" -name app-debug.apk -path '*outputs*' 2> /dev/null | head -1)")/..
adb install -r "$APK/debug/app-debug.apk" || bad "not installed"

down() { adb shell input swipe 540 1700 540 1100 600; sleep 2; }
adb shell cmd uimode night no; adb shell settings put system font_scale 2.0; sleep 3
for d in 540 440; do
  adb shell wm density $d; sleep 4
  start --es update broken; tapon Help; shot "$d-check"; tapon "Check for updates"; shot "$d-did-not-work"; down; shot "$d-did-not-work-lower"
  start --es update here; tapon "Help, update waiting"; shot "$d-here"
done
adb shell settings put system font_scale 1.0; sleep 3
for d in 540 440; do adb shell wm density $d; sleep 4; start --es update broken; tapon Help; shot "$d-normal-check"; done
adb shell cmd uimode night yes; adb shell settings put system font_scale 2.0; adb shell wm density 540; sleep 4; start --es update broken; tapon Help; shot dark-540-check
adb get-state || bad "the emulator is gone"
echo "failed: $failed"; exit $failed
