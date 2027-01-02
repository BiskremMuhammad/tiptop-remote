"""Tries look.py against a pretend GitHub on this machine."""
import http.server, json, os, re, subprocess, sys, tempfile, threading, time
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

here, work = Path(__file__).parent, Path(tempfile.mkdtemp())
stamp = lambda hours=0: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - hours * 3600))
world, bad = {}, 0


class GitHub(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass

    def give(self, code, what=None, **head):
        data = what if isinstance(what, bytes) else json.dumps(what).encode()
        self.send_response(code)
        for key, value in head.items(): self.send_header(key, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(data)

    def do(self):
        url = urlparse(self.path)
        path, query = unquote(url.path), {key: one[0] for key, one in parse_qs(url.query).items()}
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or "null")
        if path in world.get("down", []): return self.give(502, {})
        if path == "/": return self.give(200, world["page"].encode())
        if path in ("/privacy", "/win"): return self.give(307 if path == "/win" else 200, {}, Location="https://example.com/x")
        if path == "/mac": return self.give(307, {}, Location=world["mac"])
        # The login goes to GitHub's interface and nowhere else.
        if path.endswith(".xml"): return self.give(500 if self.headers.get("Authorization") else 200 if world["list"] else 404, world["list"].encode())
        if self.headers.get("Authorization") != "Bearer throwaway": return self.give(401, {})
        if path == "/repos/we/app/issues" and self.command == "POST":
            world["issues"].append({"repo": "we/app", "number": 100 + len(world["issues"]), "state": "open", "user": {"login": "github-actions[bot]", "type": "Bot"}, "created_at": stamp(), "closed_at": None, "state_reason": None, **body})
            return self.give(201, {})
        if m := re.fullmatch(r"/repos/(we/\w+)/issues/(\d+)", path):
            next(one for one in world["issues"] if one["number"] == int(m[2])).update(body)
            return self.give(200, {})
        if m := re.fullmatch(r"/repos/(we/\w+)/issues", path):
            return self.give(200, [one for one in world["issues"] if one["repo"] == m[1] and one["user"]["login"] == query["creator"]][(int(query["page"]) - 1) * 100:int(query["page"]) * 100])
        if (m := re.fullmatch(r"/repos/we/app/issues/(\d+)/comments", path)) and self.command == "POST":
            world["comments"].setdefault(int(m[1]), []).append({"user": {"id": 1, "login": "github-actions[bot]", "type": "Bot"}, "created_at": stamp(), "updated_at": stamp(), **body})
            return self.give(201, {})
        if m := re.fullmatch(r"/repos/(we/\w+)/issues/(\d+)/comments", path): return self.give(200, world["comments"].get(int(m[2]), []))
        if m := re.fullmatch(r"/repos/(we/\w+)/releases/tags/(.+)", path): return self.give(200, world["releases"][m[2]]) if m[2] in world["releases"] else self.give(404, {})
        if path == "/repos/we/app/commits/main": return self.give(200, {"sha": "a" * 40, "commit": {"committer": {"date": stamp(world["merged"])}}})
        if path == "/repos/we/app/actions/workflows/release.yml/runs": return self.give(200, {"total_count": world["runs"], "workflow_runs": [{"id": 5, "run_started_at": stamp(world["shipped"])}] * world["runs"]})
        if path == "/repos/we/app/actions/runs/5/jobs": return self.give(200, {"jobs": [{"name": "apple", "conclusion": "cancelled"}, {"name": "proof", "conclusion": world["proof"]}]})
        if path == "/repos/we/app/actions/runs/7": return self.give(200, {"run_started_at": stamp(world["began"])})
        if path == "/repos/we/app/actions/workflows/look.yml/runs" and query["branch"] == "main": return self.give(200, {"workflow_runs": world["looks"]})
        if path == "/repos/we/app/actions/workflows/look.yml/dispatches" and self.command == "POST":
            world["started"].append(body)
            return self.give(204, b"")
        self.give(404, {})

    do_GET = do_POST = do_PATCH = do_HEAD = do


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), GitHub)
threading.Thread(target=server.serve_forever, daemon=True).start()
home = f"http://127.0.0.1:{server.server_port}"
(work / "sums").write_text("a1  Old.dmg\nb2  New.dmg\n")
(work / "watch.json").write_text(json.dumps({"mac": str(work / "sums"), "builds": "release.yml", "signer": {
    "repo": "we/updates", "login": "signer[bot]", "lists": [f"http://localhost:{server.server_port}/{name}.xml" for name in ("mac", "early")],
    "stoppers": [{"repo": "we/updates", "login": "owner"}, {"repo": "we/app", "login": "agents[bot]"}]}}))
MAC, FILE, SILENT, BUILD = "The download for the Mac isn't the expected one", "https://github.com/we/app/releases/download/", "The signer is silent", "No version was built"


PAGE, LINK = '<a href="/mac">Mac</a><a href="/privacy">x</a><a href="https://github.com/we/app">x</a><a href="https://apps.microsoft.com/detail/x">x</a>', "The website has an unexpected link"


def fresh(**more):
    """All is well."""
    world.clear()
    world.update(mac=FILE + "mac%2Fv2/New.dmg", list=f'<enclosure url="{FILE}mac%2Fv2/New.zip"', page=PAGE, merged=1, runs=1, shipped=1, proof="success", comments={}, issues=[], releases={"mac/v2": {"published_at": stamp(48), "assets": [{"name": "New.dmg", "digest": "sha256:b2"}]}})
    alive()
    world.update(more)


def alive(hours=0, by="signer[bot]", renewed=None, stops=(), lifted=()):
    world["issues"] = [one for one in world["issues"] if one["title"] != "The signer is awake"]
    issue(1, "The signer is awake", by, updated_at=stamp(hours if renewed is None else renewed), body=json.dumps({"time": stamp(hours), "stops": list(stops), "lifted": list(lifted)}))


def issue(number, title, by, hours=0, repo="we/updates", **more):
    world["issues"].append({"repo": repo, "number": number, "title": title, "user": {"login": by, "type": "User" if by in ("owner", "somebody") else "Bot"}, "created_at": stamp(hours), "state": "open", "closed_at": None, "state_reason": None, "body": "", **more})


def look():
    return subprocess.run([sys.executable, here / "look.py"], capture_output=True, text=True, env={"PATH": os.environ["PATH"], "GH_TOKEN": "throwaway", "GITHUB_API_URL": home, "SITE": home, "WATCH": str(work / "watch.json"),
        "GITHUB_REPOSITORY": "we/app", "GITHUB_REPOSITORY_OWNER": "owner"})


def told(state="open"): return [one["title"] for one in world["issues"] if one["user"]["login"] == "github-actions[bot]" and one["state"] == state]


def tries(what, *titles, red=False):
    global bad
    ran = look()
    good = sorted(told()) == sorted(titles) and (ran.returncode != 0) == red
    bad += not good
    print("ok    " if good else "FAILED", what, "" if good else f"{told()} {ran.returncode} {ran.stderr[-600:]}")


def stop(repo="we/updates", by="owner", hours=1.0, title="Stop"): issue(50, title, by, hours, repo)
STOP, AGENTS = "The stop we/updates#50 isn't carried out", "The stop we/app#50 isn't carried out"


def step(name):
    """Runs what stands under that name in look.yml, as GitHub does."""
    lines = (here.parent / "workflows/look.yml").read_text().split(f"- name: {name}\n")[1].split("run: |\n")[1].split("\n")
    end = next((n for n, line in enumerate(lines) if line and not line.startswith(" " * 10)), len(lines))
    return subprocess.run(["bash", "-e", "-c", "\n".join(line[10:] for line in lines[:end])], capture_output=True, text=True, env={"PATH": os.environ["PATH"], "GH_TOKEN": "throwaway", "GITHUB_API_URL": home,
        "GITHUB_SERVER_URL": "https://github.com", "GITHUB_REPOSITORY": "we/app", "GITHUB_REPOSITORY_OWNER": "owner", "GITHUB_RUN_ID": "7", "GITHUB_RUN_NUMBER": "30"})


def goes_on(what, starts, red=False, says="", **more):
    global bad
    fresh(began=1.02, looks=[{"run_number": 30}], started=[])
    world.update(more)
    ran = step("Start the next look")
    good = world["started"] == [{"ref": "main"}] * starts and (ran.returncode != 0) == red and says in ran.stdout
    bad += not good
    print("ok    " if good else "FAILED", what, "" if good else f"{world['started']} {ran}")


goes_on("an hour later: it starts the next look, once", 1)
goes_on("the pause is missing at GitHub: it starts nothing, and says so", 0, says="::warning::", began=0.01)
goes_on("also when it is too short", 0, says="::warning::", began=0.8)
goes_on("a newer look, by hand or by the schedule, goes on with it", 0, says="Look 31", looks=[{"run_number": 31}])
goes_on("GitHub doesn't say which is the newest: it starts nothing", 0, red=True, looks=[])
goes_on("GitHub doesn't answer: it starts nothing", 0, red=True, down=["/repos/we/app/actions/runs/7"])
BLIND = "The look from outside couldn't look"
fresh(down=["/mac"]); step("Say that it couldn't look"); tries("a look that failed: the owner hears it", BLIND, red=True)
step("Say that it couldn't look"); tries("once", BLIND, red=True)
world["down"] = []; tries("it closes when it can look again")
fresh(); tries("all is well")
fresh(mac="https://example.com/New.dmg"); tries("the Mac file comes from elsewhere", MAC)
tries("it is said once", MAC)
reminders = lambda: sum("still so" in one["body"] for some in world["comments"].values() for one in some)
def reminded(what, times): global bad; bad += reminders() != times; print("ok    " if reminders() == times else "FAILED", what)
reminded("and not again within the day", 0)
world["issues"][-1]["created_at"] = stamp(25); look(); look(); reminded("open for a day: one reminder", 1)
world["comments"][world["issues"][-1]["number"]][0]["created_at"] = stamp(25); look(); reminded("and one more the next day", 2)
world["issues"][-1].update(state="closed", state_reason="completed", closed_at=stamp(2)); tries("a person closed it: a day of silence")
world["issues"][-1]["closed_at"] = stamp(25); tries("then once more", MAC)
world["mac"] = FILE + "mac%2Fv2/New.dmg"; tries("all right again: it closes its issue")
world["mac"] = "https://example.com/New.dmg"; tries("and tells at once when it comes back", MAC)
fresh(mac="https://example.com/x"); issue(60, MAC, "somebody", repo="we/app"); tries("somebody else's issue with the same words doesn't keep it silent", MAC)
fresh(); world["releases"]["mac/v2"]["assets"][0]["digest"] = "sha256:c3"; tries("another file under the same name", MAC)
# A version from the signer: no line in our file, and its address has a real slash in the tag.
SIGNED = "https://github.com/we/updates/releases/download/mac/v3%2B7/New.zip"
def signed(by="signer[bot]", listed=SIGNED, hours=48, to=SIGNED):
    fresh(mac=to, list=f'<enclosure url="{listed}" length="5"')
    world["releases"]["mac/v3+7"] = {"published_at": stamp(hours), "assets": [{"name": name, "digest": "sha256:d4", "uploader": {"login": by}} for name in ("New.zip", "New.dmg")]}
signed(); tries("the signer's public version")
signed(by="owner"); tries("the same name, but somebody else put it there", MAC)
signed(listed=SIGNED.replace("v3", "v4")); tries("the signer's file, but not the one in the public list", MAC)
IMAGE = SIGNED.replace(".zip", ".dmg")
signed(to=IMAGE); tries("the signer's disk image beside it")
signed(to=IMAGE, listed=SIGNED.replace("v3", "v4")); tries("the disk image of a version that isn't in the public list", MAC)
signed(to=IMAGE, listed=SIGNED.replace("New.zip", "Old.zip")); tries("a disk image under another name than the zip", MAC)
signed(to=IMAGE, by="owner"); tries("the disk image, but somebody else put it there", MAC)
(work / "sums").write_text("a1  Old.dmg\nb2  New.dmg\nd4  New.dmg\n"); tries("and with its line")
signed(); stop(); tries("a stop, and the signer's list has an older one", STOP)
alive(stops=["we/updates#50"]); tries("carried out")
signed(hours=0.5); stop(); alive(stops=["we/updates#50"]); tries("but the signer's list has a newer one", STOP)
fresh(page=PAGE.replace("/mac", "https://example.com/New.dmg")); tries("the button leads elsewhere", LINK)
fresh(page=PAGE + '<A HREF="//example.com/x">x</A>'); tries("a link without https", LINK)
fresh(page=PAGE + '<a href="/win">x</a>'); tries("a page of ours that leads elsewhere", LINK)
fresh(page=PAGE + '<a href="https://github.com/we/app.evil/x">x</a>'); tries("somebody else's source", LINK)
fresh(page=PAGE + '<base href="https://example.com/">'); tries("all links moved elsewhere", LINK)
fresh(page=PAGE + '<form action="/privacy"><button formaction="https://example.com/x">x</button></form>'); tries("a button that leads elsewhere", LINK)
fresh(page=PAGE + '<META HTTP-EQUIV="Refresh" CONTENT="0; url=https://example.com/x">'); tries("the page goes on by itself", LINK)
fresh(down=["/"]); tries("no front page: red, and no issue", red=True)
fresh(down=["/mac"]); tries("the website doesn't answer: red, and no issue", red=True)
fresh(mac="https://example.com/x"); look(); world.update(mac=FILE + "mac%2Fv2/New.dmg", down=["/repos/we/app/commits/main"]); tries("while it can't look at all, it closes nothing", MAC, red=True)
fresh(runs=0, merged=4); tries("merged, and nothing ever shipped")
fresh(merged=4, shipped=200); tries("merged, and nothing shipped for days")
fresh(proof=None); tries("it ships, and isn't through yet")
fresh(shipped=4); tries("the first try found no Mac, and the second did")
fresh(shipped=4, proof="skipped"); tries("four hours, and the build broke off", BUILD)
fresh(merged=30); alive(25); tries("nothing to do, and silent for 25 hours")
alive(27); tries("for 27", SILENT)
fresh(merged=2); alive(11); tries("something was merged, and silent for 11 hours")
alive(13); tries("for 13", SILENT)
fresh(merged=2); alive(13, renewed=0); tries("a comment by somebody doesn't make it look awake", SILENT)
fresh(); alive(0, by="somebody"); tries("only its own app counts", SILENT)
fresh(); stop(hours=0.3); tries("a stop, 20 minutes old")
fresh(); stop(); tries("an hour old and not carried out", STOP)
alive(stops=["we/updates#50"]); tries("carried out: it closes")
world["releases"]["mac/v2"]["published_at"] = stamp(0.5); tries("it says so, but a list has a newer version", STOP)
world["list"] = ""; tries("no list at all is as good as stopped")
fresh(list='<enclosure url="https://example.com/New.zip"'); stop(); alive(stops=["we/updates#50"]); tries("a list names a file from elsewhere", STOP)
fresh(); stop("we/app", "agents[bot]"); tries("the agents' stop", AGENTS)
fresh(); stop(by="somebody"); tries("somebody else's stop is none")
fresh(); stop(title="Stopped working"); tries("words that only begin like it are none")
fresh(); stop(title="Stop asking twice"); world["issues"][-1]["pull_request"] = {"url": "x"}; tries("nor is a pull request")
fresh(); stop(title="stop: bad version"); tries("but this is one", STOP)
fresh(); stop(); alive(stops=["we/updates#50"], lifted=["we/updates#50"]); world["releases"]["mac/v2"]["published_at"] = stamp(0.5); tries("the owner lifted it: a newer version is fine")
fresh(); stop("we/app", "agents[bot]"); alive(stops=["we/updates#50"], lifted=["we/updates#50"]); tries("the same number in the other repo isn't lifted", AGENTS)
fresh(); stop(); alive(by="somebody", stops=["we/updates#50"], lifted=["we/updates#50"]); tries("nor when somebody else says so", STOP, SILENT)
fresh(); stop(); world["comments"][50] = [{"user": {"id": 7}, "body": "go on", "created_at": stamp(1), "updated_at": stamp(1)}]; tries("nor by what is written under it", STOP)
print("Something FAILED." if bad else "All good.")
sys.exit(bool(bad))
