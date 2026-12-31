#!/usr/bin/env python3
"""Tries the jobs of release.yml that have keys: when they run at all, and what each of their steps refuses. For test.sh.

The steps are taken out of release.yml itself, and run with pretend tools, a pretend Apple and a pretend Google. No key, no network.
What only a Mac can do (signing the iPhone app) isn't tried here.
"""
import json, os, re, shutil, subprocess, sys, tempfile, textwrap
from hashlib import sha256
from pathlib import Path

flow = (Path(__file__).resolve().parents[1] / "workflows/release.yml").read_text(encoding="utf-8")
COMMIT, UPLOADS = "c" * 40, ("app-store", "app-store-2", "app-store-3", "google-play")
failed = []


def ok(what, right, more=""):
    print(f"ok: {what}" if right else f"{what}: WRONG {more}", file=sys.stdout if right else sys.stderr)
    if not right: failed.append(what)


def job(name): return re.search(rf"^  {name}:\n((?:    .*\n|  #.*\n|\n)*)", flow, re.M).group(1)
def line(name, key): return re.search(rf"^    {key}: (.*)$", job(name), re.M).group(1)


def step(name):
    """The script of the step with this name."""
    lines = flow.splitlines()
    at = next((number for number, one in enumerate(lines) if re.sub(r"^ +(- )?", "", one) == f"name: {name}"), None) or sys.exit(f"No step \"{name}\".")
    start = next(number for number in range(at, len(lines)) if re.match(r" +run: (&\w+ )?\|$", lines[number]))
    deep = len(lines[start]) - len(lines[start].lstrip())
    end = next((number for number in range(start + 1, len(lines)) if lines[number].strip() and len(lines[number]) - len(lines[number].lstrip()) <= deep), len(lines))
    return textwrap.dedent("\n".join(lines[start + 1:end])) + "\n"


# When they run. The conditions themselves, read the way GitHub does.
def runs(name, **changed):
    now = {"event": "push", "ref": "refs/heads/main", "proof": "success", "cancelled": False, "IPHONE": "on", "ANDROID": "on", "notices": "yes",
           "first": "success", "began": "yes"} | changed
    words = line(name, "if").removeprefix("${{ ").removesuffix(" }}")
    before = {"app-store-2": "app-store", "app-store-3": "app-store-2"}.get(name, "-")
    for word, value in {"!cancelled()": not now["cancelled"], "github.event_name": now["event"], "github.ref": now["ref"], "needs.proof.result": now["proof"], "vars.IPHONE": now["IPHONE"],
                        "vars.ANDROID": now["ANDROID"], "needs.android.outputs.notices": now["notices"], f"!needs.{before}.outputs.began": not now["began"], f"needs.{before}.result": now["first"]}.items():
        words = words.replace(word, repr(value))
    words = re.sub(r"contains\(fromJSON\('(.*?)'\), (.*?)\)", r"(\2 in \1)", words)
    if re.search(r"needs\.|vars\.|github\.|cancelled\(", words): sys.exit(f"{name} asks for something that this test doesn't know: {words}")
    return bool(eval(words.replace("&&", "and").replace("||", "or")))


for name, switch in (("app-store", "IPHONE"), ("google-play", "ANDROID")):
    ok(f"{name}: a version that ships is sent", runs(name))
    for what, changed in {"a run by hand": {"event": "workflow_dispatch"}, "another branch": {"ref": "refs/heads/other"}, "no proof": {"proof": "failure"}, "a proof that was left out": {"proof": "skipped"},
                          "a run that was stopped": {"cancelled": True}, "not set up yet": {switch: ""}}.items():
        ok(f"{name}: {what} sends nothing", not runs(name, **changed))
ok("google-play: a bundle without notifications isn't sent", not runs("google-play", notices="no"))
for name in ("app-store-2", "app-store-3"):
    ok(f"{name}: only when the one before got no Mac", runs(name, first="cancelled", began="") and runs(name, first="failure", began=""))
    ok(f"{name}: not after one that began, went well, was left out or stopped", not any((runs(name, first="failure"), runs(name), runs(name, first="skipped", began=""), runs(name, first="cancelled", began="", cancelled=True))))

# Only a text corrected: whats_new.py stops the job "number" (test.sh tries that). What is left is that nothing goes on without it.
needs = {name: re.findall(r"[\w-]+", line(name, "needs")) for name in re.findall(r"^  ([\w-]+):\n", flow[flow.index("\njobs:"):], re.M) if name != "number"}
def behind(name): return {name} | {more for one in needs.get(name, []) for more in behind(one)}
ok("a corrected text: every upload waits for the proof, and that for \"number\", the tests and all builds", all({"proof", "together", "tested", "apple", "android", "windows", "number"} <= behind(name) for name in UPLOADS))
ok("without the tests there is no proof, and by hand there is none at all", "(needs.tested.result == 'success' || github.event_name == 'workflow_dispatch') &&" in line("together", "if") and "github.event_name == 'push'" in line("proof", "if") and line("tested", "if") == "github.event_name == 'push'")
ok("nothing is built or proved when \"number\" stops", all("number" in needs[name] for name in ("tested", "apple", "android", "windows", "together")) and "needs.number.result == 'success'" in line("apple-2", "if") and "needs.together.result == 'success'" in line("proof", "if"))

# Where the keys are.
jobs = re.findall(r"^  ([\w-]+):\n", flow[flow.index("\njobs:"):], re.M)
ok("only the uploads get the environment with the keys", [name for name in jobs if re.search(r"^    environment:", job(name), re.M)] == list(UPLOADS))
ok("nothing else sees a key", {(name, key) for name in jobs if name not in UPLOADS for key in re.findall(r"secrets\.(\w+)", job(name))} == {("android", "FIREBASE_KEY")})
ok("the uploads fetch and run nothing from the source", not any(re.search(r"actions/checkout|\.github/|(?m:^\s*|: )make\b|gradlew|cargo", re.sub(r"\S*\.github/workflows/release\.yml", "", re.sub(r"(?m)^ *#.*$", "", job(name)))) for name in UPLOADS))
ok("the uploads can write nothing at GitHub", all(set(re.findall(r"([\w-]+): (\w+)", line(name, "permissions"))) <= {("attestations", "read"), ("id-token", "write")} for name in UPLOADS))

try_in = Path(tempfile.mkdtemp())
try:
    (tools := try_in / "bin").mkdir()
    def tool(name, words): (tools / name).write_text(words); (tools / name).chmod(0o755)
    def run(name, **env):
        place = try_in / "work"; page = try_in / "page"; page.write_text("")
        script = step(name); python = script.startswith("import ")
        done = subprocess.run([sys.executable, "-c", script] if python else ["bash", "-e", "-c", script], cwd=place, text=True, capture_output=True,
                              env={"PATH": f"{tools}:{os.environ['PATH']}", "HOME": str(try_in), "RUNNER_TEMP": str(try_in / "temp"), "GITHUB_STEP_SUMMARY": str(page), "GITHUB_OUTPUT": str(try_in / "output"), "PYTHONPATH": str(tools), "PYTHONIOENCODING": "utf-8", **env})
        return done.returncode, done.stdout + done.stderr, page.read_text(encoding="utf-8")

    # The file, with a gh that knows one proof: of this file, from this commit, by this workflow on main.
    (made := try_in / "work/made").mkdir(parents=True); (try_in / "temp/iphone").mkdir(parents=True)
    (made / "ios.zip").write_bytes(b"app"); right = sha256(b"app").hexdigest()
    tool("gh", f"""#!/bin/bash
[ "$*" = "attestation verify made/ios.zip --repo me/it --signer-workflow me/it/.github/workflows/release.yml --source-ref refs/heads/main --source-digest {COMMIT} --deny-self-hosted-runners" ] && [ -z "$NO_PROOF" ]
""")
    name = "Only the file that this run built and proved"
    given = {"FILE": "ios.zip", "SUM": right, "GITHUB_REPOSITORY": "me/it", "GITHUB_SHA": COMMIT}
    ok("the file that was built and proved", run(name, **given)[0] == 0)
    for what, changed in {"another commit": {"GITHUB_SHA": "d" * 40}, "no proof for it": {"NO_PROOF": "1"}, "another file than the build job reported": {"SUM": sha256(b"other").hexdigest()}, "no sum": {"SUM": ""}}.items():
        ok(f"refused: {what}", run(name, **given | changed)[0] != 0)
    (made / "more").write_text("x"); ok("refused: a second file", run(name, **given)[0] != 0); (made / "more").unlink()

    code, said, _ = run("The iPhone's keys are there", MISSING=" IPHONE_PROFILE")
    ok("a missing key is named, and nothing is sent", code != 0 and "IPHONE_PROFILE. Nothing was sent" in said)
    ok("all keys are there", run("The iPhone's keys are there", MISSING="")[0] == 0)
    for upload in ("app-store", "google-play"):
        asked = set(re.findall(r"(?:secrets|vars)\.(\w+) == ''", job(upload)))
        used = set(re.findall(r"\$\{\{ (?:secrets|vars)\.(\w+) \}\}", job(upload)))
        ok(f"{upload}: it looks for every key that it uses", asked == used, asked ^ used)

    # Android's values for notifications: whatever is wrong with them, the job goes on, so that the Mac and the iPhone don't wait.
    name = "Whether it gets notifications"
    for folder in ("apps/android", ".github/release"): (try_in / "work" / folder).mkdir(parents=True)
    for what, shapes, approved, answer in (("right", 0, 0, "yes"), ("missing or malformed", 1, 0, "no"), ("not the approved ones", 0, 1, "no")):
        for path, code in (("apps/android/check-firebase.sh", shapes), (".github/release/values.sh", approved)):
            (script := try_in / "work" / path).write_text(f"#!/bin/bash\nexit {code}\n"); script.chmod(0o755)
        (try_in / "output").write_text("")
        ok(f"Android's values for notifications are {what}: {answer}, and the job goes on", run(name)[0] == 0 and (try_in / "output").read_text() == f"notices={answer}\n")
    ok("a store that says no holds up neither the Mac nor the other store", not any(set(UPLOADS) & behind(name) for name in ("proof", "together")) and "google-play" not in behind("app-store-3") and not {"app-store", "app-store-2", "app-store-3"} & behind("google-play"))

    name = "The list of Android versions is online"
    if shutil.which("jq"):
        for what, answer, good in (("a right list", '{"public":{"name":"1.26.1229","build":1303}}', True), ("no list", "", False), ("a page instead of a list", "<html>", False), ("a list without a build", '{"public":{"name":"1.26.1229"}}', False)):
            tool("curl", f"#!/bin/bash\n[ -n '{answer}' ] && echo '{answer}'\n")
            ok(f"Android: {what}", (run(name)[0] == 0) == good)
        (tools / "curl").unlink()

    # Apple and Google, as urlopen would find them. "world" says how they are, and "asked" collects what changes something.
    (tools / "sitecustomize.py").write_text(textwrap.dedent('''
        import io, json, os, time, urllib.error, urllib.request
        world = json.loads(os.environ.get("WORLD", "{}")); calls = {}
        time.sleep = lambda _: None
        def answer(request, timeout=None):
            request = urllib.request.Request(request) if isinstance(request, str) else request
            address, method = request.full_url, request.get_method()
            with open(os.environ["ASKED"], "a") as file: file.write(json.dumps([method, address, request.data.decode("utf-8", "replace") if request.data else ""]) + "\\n")
            for part, replies in world.items():
                wanted, _, piece = part.partition(" ")
                if method == wanted and piece in address:
                    turn = calls[part] = calls.get(part, -1) + 1
                    reply = replies[min(turn, len(replies) - 1)]
                    if isinstance(reply, int): raise urllib.error.HTTPError(address, abs(reply), "no", {}, io.BytesIO(b'{"error": {"message": "in review", "details": [{"reason": "CHANGES_ALREADY_IN_REVIEW"}]}}' if reply < 0 else b'{"errors": [{"title": "not you"}], "error": {"message": "not you"}}'))
                    page = io.BytesIO(json.dumps(reply).encode()); page.status = 200; return page
            raise SystemExit(f"Nobody expected {method} {address}")
        urllib.request.urlopen = answer
    '''))
    tool("xcrun", '#!/bin/bash\necho "[\\"UPLOAD\\", \\"$2 $3\\", \\"\\"]" >>"$ASKED"\n[ -z "$ALTOOL_FAILS" ]\n')
    asked_file = try_in / "asked"
    def send(name, world, **env):
        asked_file.write_text(""); (try_in / "output").write_text("")
        code, said, page = run(name, WORLD=json.dumps(world), ASKED=str(asked_file), TEXT="New\n• Wake a Mac", VERSION="1.26.1231", BUILD="1711", **env)
        return code, said, page + (try_in / "output").read_text(), [one for one in map(json.loads, asked_file.read_text().splitlines()) if one[0] != "GET"]

    key = subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout"], capture_output=True, text=True, check=True).stdout
    apple = {"KEY": key, "KEY_ID": "ABC", "ISSUER": "me"}
    build = lambda state, **more: {"data": [{"id": "b", "attributes": {"processingState": state, "usesNonExemptEncryption": False, **more}}]}
    none, one = {"data": []}, {"data": [{"id": "x", "attributes": {}}]}
    tiptop = {"data": [{"id": "x", "attributes": {"bundleId": "com.biskremer.tiptop"}}, {"id": "y", "attributes": {"bundleId": "com.biskremer.tiptop.other"}}]}
    # The versions in the App Store: name, state and build of each.
    def store(*versions):
        return {"GET /appStoreVersions?": [{"data": [{"id": f"v{at}", "attributes": {"versionString": name, "appVersionState": state}} for at, (name, state, _) in enumerate(versions)]}],
                **{f"GET /appStoreVersions/v{at}/build": [{"data": {"id": build}}] for at, (_, _, build) in enumerate(versions)}}
    old = ("1.26.1229", "READY_FOR_DISTRIBUTION", "old")
    good = {"GET /v1/apps?": [tiptop], "GET /v1/betaGroups?": [one], "GET /betaBuildLocalizations": [one], "GET /v1/builds?": [none, none, build("PROCESSING"), build("VALID")],
            "PATCH /betaBuildLocalizations/x": [one], "POST /betaBuildLocalizations": [one], "POST /betaGroups/x/relationships/builds": [one], **store(old),
            "GET /v1/reviewSubmissions?": [none], "GET /reviewSubmissions/x/items": [none], "POST /v1/appStoreVersions": [{"data": {"id": "new"}}], "PATCH /v1/appStoreVersions/": [{"data": {}}],
            "GET /appStoreVersionLocalizations": [none, {"data": [{"id": "en"}, {"id": "ar"}]}], "PATCH /appStoreVersionLocalizations/": [one], "POST /v1/reviewSubmissions": [{"data": {"id": "r"}}],
            "POST /v1/reviewSubmissionItems": [one], "PATCH /v1/reviewSubmissions/": [{"data": {}}]}
    name = "Send it to TestFlight and the App Store"
    short = lambda asked: [f"{method} {address.split('/v1/')[-1]}" for method, address, _ in asked]
    in_test = ["PATCH betaBuildLocalizations/x", "POST betaGroups/x/relationships/builds"]
    to_review = ["PATCH appStoreVersionLocalizations/en", "PATCH appStoreVersionLocalizations/ar", "POST reviewSubmissions", "POST reviewSubmissionItems", "PATCH reviewSubmissions/r"]
    code, said, page, asked = send(name, good, **apple)
    ok("Apple: sent once, with the text, to the test group and then to the review", code == 0 and [one.split()[0] for one in short(asked)][0] == "UPLOAD" and short(asked)[1:] == in_test + ["POST appStoreVersions"] + to_review and "went=sent" in page, said + str(short(asked)))
    bodies = [json.loads(one[2])["data"] for one in asked[1:]]
    ok("Apple: both texts are the new one", all("Wake a Mac" in bodies[at]["attributes"]["whatsNew"] for at in (0, 3, 4)))
    ok("Apple: with this build, public by itself after the review", bodies[2]["attributes"] == {"versionString": "1.26.1231", "releaseType": "AFTER_APPROVAL", "platform": "IOS"} and bodies[2]["relationships"]["build"]["data"]["id"] == "b" and bodies[-1]["attributes"] == {"submitted": True})
    ok("Apple: nothing else in the store is changed", {key for body in bodies if isinstance(body, dict) for key in body.get("attributes", {})} == {"whatsNew", "versionString", "releaseType", "platform", "submitted"})
    ok("Apple: the key doesn't stay behind", not (try_in / "temp/iphone/upload.p8").exists())
    code, said, _, asked = send(name, good | {"GET /v1/builds?": [build("VALID")]}, **apple)
    ok("Apple: started again, it isn't uploaded twice", code == 0 and "UPLOAD" not in [one[0] for one in asked], said)
    there = good | {"GET /v1/builds?": [build("VALID")]}
    for state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "PENDING_DEVELOPER_RELEASE", "PREPARE_FOR_SUBMISSION", "REJECTED"):
        code, said, page, asked = send(name, there | store(("1.26.1229", state, "old")), **apple)
        ok(f"Apple: the first version is still {state}: it says so, waits in the test group, and isn't red", code == 0 and short(asked) == in_test and "went=waits" in page and state in page, said)
    for state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "REJECTED", "PENDING_DEVELOPER_RELEASE", "READY_FOR_REVIEW"):
        code, said, page, asked = send(name, there | store(old, ("1.26.1230", state, "other")), **apple)
        ok(f"Apple: the version before is {state}: red, and it is left alone", code != 0 and short(asked) == in_test and "went" not in page and "only in TestFlight" in said, said)
    code, said, _, asked = send(name, there | store(old, ("1.26.1230", "PREPARE_FOR_SUBMISSION", "other")), **apple)
    ok("Apple: a version that was begun is used", code == 0 and short(asked) == in_test + ["PATCH appStoreVersions/v1"] + to_review, said)
    code, said, page, asked = send(name, there | store(old, ("1.26.1231", "WAITING_FOR_REVIEW", "b")), **apple)
    ok("Apple: started again, it isn't sent to the review twice", code == 0 and short(asked) == in_test and "went=sent" in page, said)
    code, said, page, asked = send(name, there | store(("1.26.1231", "READY_FOR_DISTRIBUTION", "b")), **apple)
    ok("Apple: public already", code == 0 and short(asked) == in_test and "went=sent" in page, said)
    begun = {"GET /v1/reviewSubmissions?": [one]}
    code, said, _, asked = send(name, there | store(old, ("1.26.1231", "READY_FOR_REVIEW", "b")) | begun | {"GET /reviewSubmissions/x/items": [one]}, **apple)
    ok("Apple: broken off before the last word, only that is said", code == 0 and short(asked) == in_test + ["PATCH reviewSubmissions/x"], said)
    code, said, _, asked = send(name, there | begun, **apple)
    ok("Apple: an empty submission is used", code == 0 and "POST reviewSubmissions" not in short(asked) and short(asked)[-1] == "PATCH reviewSubmissions/x", said)
    for what, world in {"something else that somebody began to send": begun | {"GET /reviewSubmissions/x/items": [one]}, "a newer version": store(("1.26.1232", "READY_FOR_DISTRIBUTION", "z")), "a newer version that isn't out": store(old, ("1.27.101", "PREPARE_FOR_SUBMISSION", "z")),
                        "a second one of the same day": store(("1.26.1231", "READY_FOR_DISTRIBUTION", "z")), "an open question about encryption": {"GET /v1/builds?": [build("VALID", usesNonExemptEncryption=None)]}}.items():
        code, said, _, asked = send(name, there | world, **apple)
        ok(f"Apple: {what} stops it before the store is changed", code != 0 and short(asked) == in_test, said)
    unanswered = {"GET /v1/builds?": [build("VALID", usesNonExemptEncryption=None)]}
    ok("Apple: the open question about encryption is told plainly, also while the store isn't open", all("asks about encryption" in send(name, there | world | unanswered, **apple)[2] for world in ({}, store(("1.26.1229", "IN_REVIEW", "old")))))
    ok("Apple: a version without texts isn't sent to the review", (lambda all: all[0] != 0 and "reviewSubmission" not in str(all[3]))(send(name, there | {"GET /appStoreVersionLocalizations": [none]}, **apple)))
    ok("Apple: a key that may not send to the review is red", send(name, there | {"POST /v1/reviewSubmissions": [403]}, **apple)[0] != 0)
    for what, world in {"a key that Apple doesn't know": {"GET /v1/apps?": [401]}, "a key that doesn't see Tiptop": {"GET /v1/apps?": [none]}}.items():
        code, _, _, asked = send(name, good | world, **apple)
        ok(f"Apple: {what} stops it before anything is sent", code != 0 and not asked)
    ok("Apple: a file that Apple refuses is red", send(name, good | {"GET /v1/builds?": [none, build("INVALID")]}, **apple)[0] != 0)
    ok("Apple: an upload that breaks off is red", send(name, good, ALTOOL_FAILS="1", **apple)[0] != 0)

    (try_in / "temp/signed.aab").write_bytes(b"bundle")
    google = {"PROVIDER": "projects/1/providers/github", "UPLOADER": "up@example.com", "ACTIONS_ID_TOKEN_REQUEST_URL": "https://github.example/token?x=1", "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "t"}
    good = {"GET play.google.com": [{}], "GET github.example": [{"value": "g"}], "POST sts.googleapis.com": [{"access_token": "s"}], "POST generateAccessToken": [{"accessToken": "a"}], "GET /tracks/": [{"releases": [{"versionCodes": ["1680"]}]}],
            "GET /bundles": [{"bundles": [{"versionCode": 1680}]}], "POST /upload/": [{"versionCode": 1711}], "PUT /tracks/": [{}], "POST :commit": [{}], "POST /edits": [{"id": "e"}]}
    name = "Send it to Google Play"
    tracks = lambda: {track for one in map(json.loads, asked_file.read_text().splitlines()) for track in re.findall(r"/tracks/(\w+)", one[1])}
    commits = lambda asked: [one for one in asked if ":commit" in one[1]]
    code, said, page, asked = send(name, good, **google)
    release = json.loads(asked[-2][2])
    ok("Google: sent for everybody, with the text", code == 0 and tracks() == {"production"} and release["track"] == "production" and "Wake a Mac" in release["releases"][0]["releaseNotes"][0]["text"] and release["releases"][0]["versionCodes"] == ["1711"] and "went=sent" in page, said)
    ok("Google: all of it at once, and no word about countries", release["releases"][0]["status"] == "completed" and set(release["releases"][0]) == {"name", "versionCodes", "status", "releaseNotes"} and set(release) == {"track", "releases"})
    ok("Google: a version in review isn't taken back", asked[-1][1].endswith(":commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW"))
    code, said, page, _ = send(name, good | {"POST :commit": [-400]}, **google)
    ok("Google: the version before is still in review: red", code != 0 and "went" not in page and "isn't out" in said, said)
    first = good | {"GET play.google.com": [404]}
    code, said, page, _ = send(name, first, **google)
    ok("Google: no public version yet: it waits in the internal test, and isn't red", code == 0 and tracks() == {"internal"} and "went=waits" in page, said)
    code, said, page, _ = send(name, first | {"POST :commit": [-400]}, **google)
    ok("Google: the first one is still in review, and nothing else goes in: it says so, and isn't red", code == 0 and tracks() == {"internal"} and "went=waits" in page and "isn't there yet" in page, said)
    ok("Google: the first version of a track", send(name, first | {"GET /tracks/": [404]}, **google)[0] == 0)
    code, said, _, asked = send(name, good | {"GET /bundles": [{"bundles": [{"versionCode": 1711}]}]}, **google)
    ok("Google: started again, the bundle isn't sent twice", code == 0 and not [one for one in asked if "/upload/" in one[1]], said)
    code, said, page, asked = send(name, good | {"GET /tracks/": [{"releases": [{"versionCodes": ["1711"]}]}]}, **google)
    ok("Google: there already", code == 0 and not commits(asked) and "went=sent" in page, said)
    for what, world in {"a newer build is there already": {"GET /tracks/": [{"releases": [{"versionCodes": ["1712"]}]}]}, "Google doesn't let this job in": {"POST sts.googleapis.com": [403]}, "its page in the store doesn't answer": {"GET play.google.com": [503]},
                        "the wrong upload key": {"POST /upload/": [403]}, "another build in the bundle": {"POST /upload/": [{"versionCode": 9}]}}.items():
        code, _, _, asked = send(name, good | world, **google)
        ok(f"Google: {what}, and nobody gets anything", code != 0 and not commits(asked))

    # The page at the end.
    for what, changed, words in (("not set up yet", {"IPHONE": "off", "ANDROID": "off"}, "setup for it isn't done yet"), ("sent", {}, "App Store: sent for everybody"), ("the first version isn't out", {"IPHONE": "waits"}, "not public yet"), ("failed", {"IPHONE": "failed"}, "NOT sent"), ("by hand", {"GITHUB_EVENT_NAME": "workflow_dispatch"}, "nothing was tested, signed or sent")):
        code, said, page = run("Where everything went", **{"VERSION": "1.26.1231", "BUILD": "1711", "RELEASE": "yes", "GITHUB_EVENT_NAME": "push", "IPHONE": "sent", "ANDROID": "sent"} | changed)
        ok(f"the page says: {what}", code == 0 and words in page, said)
finally: shutil.rmtree(try_in)
sys.exit(f"{len(failed)} wrong: {'; '.join(failed)}" if failed else 0)
