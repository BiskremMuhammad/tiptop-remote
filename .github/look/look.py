"""Looks from outside whether releases go as they should, and tells the owner in an issue when they don't. See look.yml.

It only reads what is public, and can write nothing but issues in this repo. It says each thing once, reminds once a day, and closes its issue by itself when all is well again.
What is watched stands in watch.json, next to this file:
  mac      the file with the SHA-256 of the disk images that /mac may give out. It may also give out the zip of the signer's public list, and the
           signer's disk image beside that zip
  builds   the workflow that makes a version when one is to ship, or nothing. Days without one are normal
  signer   {"repo", "login", "stoppers", "lists"}: where the signed versions lie, the name of the signer's app, who may stop it in which repo, and the
           addresses of its lists, or nothing
"""
import json, os, re, sys, time, urllib.error, urllib.parse, urllib.request
from datetime import datetime
from html.parser import HTMLParser
from pathlib import Path

GITHUB = os.environ.get("GITHUB_API_URL", "https://api.github.com")
REPO, OWNER = os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_REPOSITORY_OWNER"]
BOT = "github-actions[bot]"
watch = json.loads(Path(os.environ.get("WATCH", Path(__file__).parent / "watch.json")).read_text())
now = time.time()
MINUTE, HOUR, DAY = 60, 3600, 86400


class Stays(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_): return None


def ask(address, body=None, method=None, headers={}):
    """The status, the headers and at most 5 MB. It follows no redirect, and the login goes only to GitHub."""
    request = urllib.request.Request(address, method=method, data=json.dumps(body).encode() if body is not None else None, headers={"User-Agent": "look-from-outside", **headers})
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


def pages(path):
    """All of a list, one page after the other."""
    everything = []
    for page in range(1, 50):
        some = github(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
        everything += some
        if len(some) < 100: return everything
    raise ValueError(f"too much in {path}")


at = lambda text: datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()
name = lambda login: urllib.parse.quote(login, safe="")
SITE = os.environ.get("SITE", "https://tiptop.biskremer.com")
# The repo, the release's tag and the file. The signer writes the slash in a tag as it is, others as %2F.
FROM_US = r"https://github\.com/({})/releases/download/([^?#\"]+)/([^/?#\"]+)"
wrong = {}   # what is wrong now: the title, and what to do


def the_mac_file():
    allowed = {line.split()[0] for line in Path(watch["mac"]).read_text().splitlines() if line.strip()}
    code, head, _ = ask(f"{SITE}/mac", method="HEAD")
    to = head.get("Location", "")
    # Only the address, not the file: 24 downloads a day would spoil the count of the real ones. GitHub itself says the sum of each file it holds.
    signer = watch.get("signer") or {"repo": REPO}
    there = re.fullmatch(FROM_US.format("|".join(map(re.escape, {REPO, signer["repo"]}))), to)
    if code in (301, 302, 303, 307, 308) and there:
        release = github(f"repos/{there[1]}/releases/tags/{there[2]}")
        for file in release["assets"]:
            if file["name"] != urllib.parse.unquote(there[3]): continue
            if (file.get("digest") or "").removeprefix("sha256:") in allowed: return
            # The signer's own file, in the list for everybody, or the disk image with the same name in the same release. Whoever puts another one in its place can't do that as the signer.
            listed = re.sub(r"\.dmg$", ".zip", to)
            if there[1] == signer["repo"] != REPO and file["uploader"]["login"] == signer["login"] and f'<enclosure url="{listed}"'.encode() in ask(signer["lists"][0])[2]: return
    elif code >= 500: raise ValueError(f"the website answers {code}")
    wrong["The download for the Mac isn't the expected one"] = (
        f"The website's address for the Mac gives out a file that is neither the signer's public version nor in `{watch['mac']}` on main. If a disk image was just put there by hand, its line is missing. "
        "If not, take the button off the website until it is clear where the file comes from.")


class Links(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.to = []
        self.feed(text)

    def handle_starttag(self, tag, attributes):
        self.to += [value or "" for key, value in attributes if tag in ("a", "area", "form", "base", "button", "input") and key in ("href", "action", "formaction")]
        # A page that goes on by itself. Ours never does, so its whole text counts as an unexpected link.
        if tag == "meta" and any(key == "http-equiv" and (value or "").strip().lower() == "refresh" for key, value in attributes): self.to.append(f"refresh {dict(attributes).get('content')}")


def the_front_page():
    """The Mac's button leads to /mac, and every other link to a page of ours, to our source or to a store."""
    code, _, data = ask(f"{SITE}/")
    if code != 200: raise ValueError(f"the website answers {code}")
    to = set(Links(data.decode()).to)
    elsewhere = re.compile(rf"https://(github\.com/{re.escape(REPO)}|apps\.apple\.com/.*|play\.google\.com/.*|apps\.microsoft\.com/.*|wa\.me/.*)|mailto:.*|#.*")
    strange = set() if "/mac" in to else {"nothing leads to /mac"}
    for link in to:
        if re.fullmatch(r"/([\w-]+)?", link):
            # A page of ours that leads somewhere else is like a link to there. A missing one is another matter.
            if link != "/mac" and ask(SITE + link, method="HEAD")[0] in (301, 302, 303, 307, 308): strange.add(link)
        elif not elsewhere.fullmatch(link): strange.add(link)
    if strange:
        wrong["The website has an unexpected link"] = (f"On the front page: `{', '.join(sorted(strange))[:300].replace('`', '')}`. If it is meant to be there, it is missing in `.github/look/look.py`. "
            "If not, put the last version of the website back.")


def the_builds():
    runs = github(f"repos/{REPO}/actions/workflows/{watch['builds']}/runs?event=push&branch=main&per_page=1")["workflow_runs"]
    # The time of its last try.
    if not runs or now - at(runs[0]["run_started_at"]) < 3 * HOUR: return
    # What GitHub calls the whole run says little: it is a failure too when only a second try found a Mac. The proof is made after the tests and the Mac's build.
    jobs = github(f"repos/{REPO}/actions/runs/{runs[0]['id']}/jobs?filter=latest&per_page=100")["jobs"]
    if any(job["name"] == "proof" and job["conclusion"] == "success" for job in jobs): return
    wrong["No version was built"] = (f"The last version that was to ship began more than three hours ago, and `{watch['builds']}` didn't finish it. "
        "An agent has to look at that run, and start it again if GitHub only had no machine.")


def is_stop(issue):
    """The same rule as in the signer: "Stop" is the whole first word, and it is no pull request."""
    return "pull_request" not in issue and re.match(r"\s*stop\b", issue["title"], re.I) is not None


def the_signer(head):
    signer = watch["signer"]
    # Only what its own app wrote counts. The older one of GitHub's time and its own: a comment by anybody renews GitHub's.
    lives = [one for one in pages(f"repos/{signer['repo']}/issues?creator={name(signer['login'])}&state=all") if one["user"]["login"] == signer["login"] and one["title"] == "The signer is awake"]
    life = {"stops": [], "lifted": [], **(json.loads(lives[0]["body"]) if lives else {})}
    last = min(at(lives[0]["updated_at"]), at(life["time"])) if lives else 0
    since = time.strftime("%d %B, %H:%M UTC", time.gmtime(last)) if last else "ever"

    stops = []
    for one in signer["stoppers"]:
        stops += [(one["repo"], stop) for stop in pages(f"repos/{one['repo']}/issues?creator={name(one['login'])}&state=all") if stop["user"]["login"] == one["login"] and is_stop(stop)]
    # The owner lifts one on the signer's Mac, and it says so. What is written under a stop counts for nothing.
    stops = [(repo, stop) for repo, stop in stops if f"{repo}#{stop['number']}" not in life["lifted"]]
    for repo, stop in stops:
        which, why = f"{repo}#{stop['number']}", None
        if which not in life["stops"] and now - at(stop["created_at"]) > 30 * MINUTE: why = "The signer hasn't carried it out yet. Its Mac may be off."
        for address in signer["lists"]:
            code, _, data = ask(address)
            # No list means that nobody gets anything, which is what a stop wants.
            if code == 404: continue
            if code != 200: raise ValueError(f"the list answers {code}")
            from_where = re.search('<enclosure url="' + FROM_US.format("[^/\"]+/[^/\"]+") + '"', data.decode())
            if not from_where or from_where[1] not in (signer["repo"], REPO): why = "A list names a file from somewhere else."; continue
            release = github(f"repos/{from_where[1]}/releases/tags/{from_where[2]}")
            if at(release["published_at"]) > at(stop["created_at"]): why = "A list names a version that came out after the stop."
        if why:
            wrong[f"The stop {which} isn't carried out"] = (f"{why}\n\nTo stop it without the signer: https://github.com/{signer['repo']}/settings/pages, **Unpublish site**. "
                "Then no Tiptop finds a new version, and all go on working. A Mac that has already loaded one still puts it in.")

    # A Mac that is off at night is normal.
    quiet = now - last
    if quiet > 26 * HOUR or at(head["commit"]["committer"]["date"]) > last and quiet > 12 * HOUR:
        wrong["The signer is silent"] = f"It said nothing since {since}. No new version goes out until it does, and nothing breaks. Turn its Mac on. If it is on, an agent has to look."


def tell(failed):
    ours = [one for one in pages(f"repos/{REPO}/issues?creator={name(BOT)}&state=all") if one["user"]["login"] == BOT and one["user"]["type"] == "Bot" and "pull_request" not in one]
    mark = "\n\nThis closes by itself when it is all right again."
    for title, what in wrong.items():
        print("WRONG", title)
        same = [one for one in ours if one["title"] == title]
        # While it stands open, once a day: a message that only stays silent could have been opened again by somebody.
        if there := next((one for one in same if one["state"] == "open"), None):
            said = [at(one["created_at"]) for one in pages(f"repos/{REPO}/issues/{there['number']}/comments") if one["user"]["login"] == BOT and one["user"]["type"] == "Bot"]
            if now - max([at(there["created_at"]), *said]) > DAY - 10 * MINUTE: github(f"repos/{REPO}/issues/{there['number']}/comments", {"body": f"@{OWNER} It is still so."})
            continue
        # One that a person closed is told again after a day, if it is still so. One that this closed was over.
        if any(one["state_reason"] != "not_planned" and now - at(one["closed_at"]) < DAY for one in same): continue
        github(f"repos/{REPO}/issues", {"title": title, "body": f"@{OWNER} {what}{mark}"})
    # A look that didn't work says nothing about whether it is over.
    for one in ours:
        if one["state"] == "open" and one["body"].endswith(mark) and one["title"] not in wrong and not failed:
            github(f"repos/{REPO}/issues/{one['number']}", {"state": "closed", "state_reason": "not_planned"}, "PATCH")
            print("over", one["title"])


failed, head = [], None
for what, look in {"mac": lambda: (the_mac_file(), the_front_page()), "builds": the_builds, "signer": lambda: the_signer(head)}.items():
    if not watch.get(what): print(what, "isn't watched yet"); continue
    try:
        head = head or github(f"repos/{REPO}/commits/main")
        look()
        print(what, "was looked at")
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error: failed.append(f"{what}: {type(error).__name__} {error}")
tell(failed)
# A red run: GitHub mails that, and the signer notices when none was green for some hours.
if failed: sys.exit("Couldn't look: " + "; ".join(failed))
