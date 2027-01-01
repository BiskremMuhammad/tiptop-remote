"""Tries look.py without a network."""
import base64, subprocess, sys, tempfile
from pathlib import Path
from look import leads, problem, signed

def ok(what, is_so):
    print("ok:" if is_so else "WRONG:", what)
    if not is_so: sys.exit(1)

base = "https://github.com/BiskremMuhammad/tiptop-updates/releases/download/"
ok("our file", leads(base + "windows%2Fv1.27.105%2B1800/Tiptop-Setup.exe") == leads(base + "windows/v1.27.105+1800/Tiptop-Setup.exe") == ("1.27.105", 1800))
for to in ("", base + "mac%2Fv1.27.105%2B1800/Tiptop-Setup.exe", base + "windows%2Fv1.27.105%2B1800/Other.exe", base.replace("tiptop-updates", "other") + "windows%2Fv1.27.105%2B1800/Tiptop-Setup.exe",
           base.replace("https://", "https://x@") + "windows%2Fv1.27.105%2B1800/Tiptop-Setup.exe", base + "windows%2Fv1.27.105%2B1800/Tiptop-Setup.exe?x"): ok(f"not ours: {to[-60:]}", leads(to) is None)

with tempfile.TemporaryDirectory() as place:
    place = Path(place)
    run = lambda *options: subprocess.run(["openssl", *options], check=True, capture_output=True)
    run("genpkey", "-algorithm", "ed25519", "-out", place / "key")
    run("pkey", "-in", place / "key", "-pubout", "-outform", "DER", "-out", place / "public")
    public = base64.b64encode((place / "public").read_bytes()[-32:]).decode()
    text = f"tiptop windows update v1\nversion 1.27.105\nbuild 1800\nsize 5\nsha256 {'a' * 64}\ndate 2027-01-05T10:00:00Z\n".encode()
    def sign(text):
        (place / "text").write_bytes(text)
        run("pkeyutl", "-sign", "-rawin", "-inkey", place / "key", "-in", place / "text", "-out", place / "signature")
        return base64.b64encode((place / "signature").read_bytes()) + b"\n" + text
    good = signed(sign(text), public)
    ok("a list that we signed", good == {"version": "1.27.105", "build": 1800, "size": 5, "sum": "a" * 64})
    ok("one that was changed", not signed(sign(text).replace(b"1800", b"1801"), public))
    ok("one that somebody else signed", not signed(sign(text), base64.b64encode(bytes(32)).decode()))
    ok("one for something else", not signed(sign(text.replace(b"windows", b"mac")), public))
    ok("no list at all", not signed(b"<html>", public))

there, asset = ("1.27.105", 1800), (5, "a" * 64)
ok("all is well", problem(there, asset, True, good) is None)
ok("an older version than the newest", problem(("1.27.104", 1790), (7, "b" * 64), True, good) is None)
ok("before the first list", problem(there, asset, True, None) is None)
for what, values in {"no file": (there, None, True, good), "no proof": (there, asset, False, good), "a wrong list": (there, asset, True, False), "ahead of the list": (("1.27.106", 1801), asset, True, good),
                     "another sum": (there, (5, "b" * 64), True, good), "another size": (there, (6, "a" * 64), True, good)}.items(): ok(f"told: {what}", problem(*values))
