"""Looks from outside whether the website's Windows download is exactly a file that we released. See windows-look.yml.

It reads what is public and can write nothing but one issue in this repo. It loads no installer: GitHub itself says the SHA-256 of each file it holds.
  the website's /windows   leads to one Tiptop-Setup.exe in a release of tiptop-updates, or isn't there yet
  GitHub's proof           release.yml on main built exactly that file
  the signed list          it is there and our update key signed it. For the same build it names the same file, and the website is never ahead of it
"""
import base64, binascii, json, os, re, subprocess, sys, tempfile, urllib.error, urllib.request
from pathlib import Path

GITHUB = "https://api.github.com"
REPO, OWNER = os.environ.get("GITHUB_REPOSITORY", "BiskremMuhammad/tiptop-remote"), os.environ.get("GITHUB_REPOSITORY_OWNER", "BiskremMuhammad")
FILES, SITE, LIST = "BiskremMuhammad/tiptop-updates", "https://tiptop.biskremer.com", "https://updates.tiptop.biskremer.com/windows.txt"
TITLE, BOT = "The download for Windows isn't the expected one", "github-actions[bot]"


class Stays(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_): return None


def ask(address, body=None, method=None):
    """The status, the headers and at most 5 MB. It follows no redirect, and the login goes only to GitHub."""
    request = urllib.request.Request(address, method=method, data=json.dumps(body).encode() if body is not None else None, headers={"User-Agent": "look-from-outside"})
    if address.startswith(GITHUB + "/"):
        request.add_header("Accept", "application/vnd.github+json")
        request.add_header("Authorization", f"Bearer {os.environ['GH_TOKEN']}")
    try:
        with urllib.request.build_opener(Stays).open(request, timeout=30) as answer: code, head, data = answer.status, answer.headers, answer.read(5_000_001)
    except urllib.error.HTTPError as error: code, head, data = error.code, error.headers, b""
    if len(data) > 5_000_000: raise ValueError(f"too much from {address}")
    return code, head, data


def github(path, body=None, method=None):
    code, _, data = ask(f"{GITHUB}/{path}", body, method)
    if not 200 <= code < 300: raise ValueError(f"GitHub answers {code} to {path}")
    return json.loads(data)


def signed(data, key):
    """What stands in the list, if the key signed it. Otherwise None."""
    first, _, rest = data.partition(b"\n")
    try: signature, raw = base64.b64decode(first, validate=True), base64.b64decode(key, validate=True)
    except binascii.Error: return None
    with tempfile.TemporaryDirectory() as place:
        place = Path(place)
        # How a raw Ed25519 key looks to openssl.
        for name, what in {"key": bytes.fromhex("302a300506032b6570032100") + raw, "signature": signature, "signed": rest}.items(): (place / name).write_bytes(what)
        if subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", place / "key", "-rawin", "-in", place / "signed", "-sigfile", place / "signature"],
                          capture_output=True).returncode: return None
    found = re.match(rb"tiptop windows update v1\nversion ([\d.]+)\nbuild (\d+)\nsize (\d+)\nsha256 ([0-9a-f]{64})\n", rest)
    return found and {"version": found[1].decode(), "build": int(found[2]), "size": int(found[3]), "sum": found[4].decode()}


def leads(to):
    """The version and the build of the file that the website leads to, or None if it is no file of ours."""
    found = re.fullmatch(rf"https://github\.com/{re.escape(FILES)}/releases/download/windows(?:/|%2F)v(\d+\.\d+\.\d+)(?:\+|%2B)(\d+)/Tiptop-Setup\.exe", to)
    return found and (found[1], int(found[2]))


def proved(sum):
    """Whether release.yml on main made exactly this file."""
    code, _, data = ask(f"{GITHUB}/repos/{REPO}/attestations/sha256:{sum}?per_page=30")
    if code == 404: return False
    if code != 200: raise ValueError(f"GitHub answers {code} about the proof")
    for one in json.loads(data)["attestations"]:
        try:
            said = json.loads(base64.b64decode(one["bundle"]["dsseEnvelope"]["payload"]))
            made = said["predicate"]["buildDefinition"]["externalParameters"]["workflow"]
            if any(file["digest"]["sha256"] == sum for file in said["subject"]) and (made["path"], made["ref"]) == (".github/workflows/release.yml", "refs/heads/main"): return True
        except (KeyError, TypeError): continue
    return False


def problem(there, asset, is_proved, listed):
    """In words, or None. `listed`: what the list says, None if there is none, False if our key didn't sign it."""
    version, build = there
    if not asset: return "It leads to a file that isn't there."
    if not is_proved: return "No proof says that our workflow on main built this file."
    if listed is None: return "There is no signed list for updates. Without one the website gives out nothing, and no Tiptop learns of a new version."
    if listed is False: return "Our key didn't sign the list for updates. No Tiptop takes anything from it."
    if build > listed["build"]: return "The website gives out a newer version than the signed list names."
    if build == listed["build"] and (version, *asset) != (listed["version"], listed["size"], listed["sum"]): return "The file is another one than the signed list names."
    return None


def look():
    code, head, _ = ask(f"{SITE}/windows", method="HEAD")
    if code == 404: print("The website has no download for Windows yet"); return None
    if code >= 500: raise ValueError(f"the website answers {code}")
    there = leads(head.get("Location", "")) if code in (301, 302, 303, 307, 308) else None
    if not there: return "`/windows` leads somewhere else than to one of our files."
    code, _, data = ask(f"{GITHUB}/repos/{FILES}/releases/tags/windows/v{there[0]}+{there[1]}")
    if code not in (200, 404): raise ValueError(f"GitHub answers {code} about the release")
    files = [one for one in json.loads(data)["assets"] if one["name"] == "Tiptop-Setup.exe"] if code == 200 else []
    asset = (files[0]["size"], (files[0]["digest"] or "").removeprefix("sha256:")) if files else None
    code, _, data = ask(LIST)
    if code not in (200, 404): raise ValueError(f"the list answers {code}")
    key = re.search(r"^TIPTOP_UPDATE_KEY = (\S+)", Path("apps/mac/Config/App.xcconfig").read_text(), re.M)[1]
    return problem(there, asset, bool(asset) and proved(asset[1]), None if code == 404 else signed(data, key) or False)


def tell(what):
    ours = [one for one in github(f"repos/{REPO}/issues?creator={BOT.replace('[', '%5B').replace(']', '%5D')}&state=open&per_page=100") if one["user"]["login"] == BOT and one["title"] == TITLE]
    if what and not ours:
        github(f"repos/{REPO}/issues", {"title": TITLE, "body": f"@{OWNER} {what}\n\nTake the button for Windows off the website until it is clear where the file comes from.\n\nWhen it is all right again, this closes by itself. It comes from `windows-look.yml`."})
    for one in ours if not what else []: github(f"repos/{REPO}/issues/{one['number']}", {"state": "closed", "state_reason": "completed"}, "PATCH")


if __name__ == "__main__":
    what = look()
    print("WRONG: " + what if what else "All right")
    tell(what)
    # GitHub mails a red run too.
    if what: sys.exit(1)
