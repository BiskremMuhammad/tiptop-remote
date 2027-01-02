#!/usr/bin/env python3
"""Tries the jobs of release.yml that have keys: when they run at all, and what each of their steps refuses. For test.sh.

The steps are taken out of release.yml itself, and run with pretend tools, a pretend Apple and a pretend Google. No key, no network.
What only a Mac can do (signing the iPhone app) isn't tried here.
"""
import json, os, re, shutil, subprocess, sys, tempfile, textwrap
from hashlib import sha256
from pathlib import Path

flow = (Path(__file__).resolve().parents[1] / "workflows/release.yml").read_text(encoding="utf-8")
COMMIT, UPLOADS = "c" * 40, ("testflight", "testflight-2", "testflight-3", "google-play")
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
    now = {"event": "push", "ref": "refs/heads/main", "proof": "success", "cancelled": False, "IPHONE": "on", "ANDROID": "on", "notices": "yes"} | changed
    words = line(name, "if").removeprefix("${{ ").removesuffix(" }}")
    for word, value in {"!cancelled()": not now["cancelled"], "github.event_name": now["event"], "github.ref": now["ref"], "needs.proof-others.result": now["proof"], "vars.IPHONE": now["IPHONE"],
                        "vars.ANDROID": now["ANDROID"], "needs.android.outputs.notices": now["notices"]}.items():
        words = words.replace(word, repr(value))
    if re.search(r"needs\.|vars\.|github\.|cancelled\(", words): sys.exit(f"{name} asks for something that this test doesn't know: {words}")
    return bool(eval(words.replace("&&", "and").replace("||", "or")))


for name, switch in (("testflight", "IPHONE"), ("google-play", "ANDROID")):
    ok(f"{name}: a version that ships is sent", runs(name))
    for what, changed in {"a run by hand": {"event": "workflow_dispatch"}, "another branch": {"ref": "refs/heads/other"}, "no proof": {"proof": "failure"}, "a proof that was left out": {"proof": "skipped"},
                          "a run that was stopped": {"cancelled": True}, "not set up yet": {switch: ""}}.items():
        ok(f"{name}: {what} sends nothing", not runs(name, **changed))
ok("google-play: a bundle without notifications isn't sent", not runs("google-play", notices="no"))


# The two more tries for a job that got no Mac. $tries: of each one before, its result and whether it began.
def again(name, *tries, **changed):
    words, first = line(name, "if").removeprefix("${{ ").removesuffix(" }}"), re.sub(r"-\d$", "", name)
    now = {"needs.number.result": "success", "needs.proof-others.result": "success", "vars.IPHONE": "on"} | changed
    for number, (result, began) in enumerate(tries, 1):
        one = first if number == 1 else f"{first}-{number}"
        now |= {f"!needs.{one}.outputs.began": not began, f"needs.{one}.result": result}
    for word in sorted(now, key=len, reverse=True): words = words.replace(word, repr(now[word]))
    words = words.replace("always()", "True").replace("&&", "and")
    if re.search(r"needs\.|vars\.|github\.|\w\(", words): sys.exit(f"{name} asks for something that this test doesn't know: {words}")
    return bool(eval(words))


for first in ("mac", "iphone", "testflight"):
    second, third, went, left = f"{first}-2", f"{first}-3", ("success", "yes"), ("skipped", "")
    # Whatever GitHub calls one that never began. With "!cancelled()" it left out the next one, so that word mustn't come back.
    for word in ("cancelled", "failure", "", "abandoned"):
        none = (word, "")
        ok(f"{first}: \"{word}\" without a Mac is tried again, twice", again(second, none) and again(third, none, none))
    ok(f"{first}: no more tries after one that began, or went well", not any((again(second, went), again(third, went, left), again(second, ("failure", "yes")), again(third, ("failure", "yes"), left),
                                                                              again(third, none, went), again(third, none, ("failure", "yes")))))
    ok(f"{first}: each try sees all before it, and asks with always()", all(line(one, "if").startswith("${{ always() && ") for one in (second, third)) and first in re.findall(r"[\w-]+", line(third, "needs")) and second in re.findall(r"[\w-]+", line(third, "needs")))
for name, tries in (("testflight-2", [none]), ("testflight-3", [none, none])):
    for what, changed in {"without the proof": {"needs.proof-others.result": "skipped"}, "a proof that failed": {"needs.proof-others.result": "failure"}, "not set up yet": {"vars.IPHONE": ""}}.items():
        ok(f"{name}: {what} sends nothing", not again(name, *tries, **changed))

# Only a text corrected: whats_new.py stops the job "number" (test.sh tries that). What is left is that nothing goes on without it.
needs = {name: re.findall(r"[\w-]+", line(name, "needs")) for name in re.findall(r"^  ([\w-]+):\n", flow[flow.index("\njobs:"):], re.M) if name != "number"}
def behind(name): return {name} | {more for one in needs.get(name, []) for more in behind(one)}
ok("a corrected text: every upload waits for the proof, and that for \"number\", the tests and all builds", all({"proof-others", "together", "tested", "mac", "iphone", "android", "windows", "number"} <= behind(name) for name in UPLOADS))
ok("the Mac waits for no other app, and for the tests all the same", behind("proof") == {"proof", "number", "tested", "mac", "mac-2", "mac-3"} and "needs.tested.result == 'success'" in line("proof", "if"))
ok("exactly one job has the name that the Mac's signer asks for", not re.findall(r"^    name: ", flow, re.M) and flow.count("\n  proof:\n") == 1)
ok("without the tests there is no proof, and by hand there is none at all", "(needs.tested.result == 'success' || github.event_name == 'workflow_dispatch') &&" in line("together", "if") and all("github.event_name == 'push'" in line(one, "if") for one in ("proof", "proof-others")) and line("tested", "if") == "github.event_name == 'push'")
ok("nothing is built or proved when \"number\" stops", all("number" in needs[name] for name in ("tested", "mac", "iphone", "android", "windows", "together", "proof")) and all("needs.number.result == 'success'" in line(one, "if") for one in ("mac-2", "mac-3", "iphone-2", "iphone-3", "proof")) and "needs.together.result == 'success'" in line("proof-others", "if"))
ok("the last page comes also when something broke off, but not without a version", line("sent", "if") == "${{ !cancelled() && needs.number.result == 'success' }}")

# Where the keys are.
jobs = re.findall(r"^  ([\w-]+):\n", flow[flow.index("\njobs:"):], re.M)
ok("only the uploads and the build of Windows get the environment with the keys", [name for name in jobs if re.search(r"^    environment: *release$", job(name), re.M)] == [name for name in jobs if name in (*UPLOADS, "windows")])
ok("no other environment", not [name for name in jobs if name not in (*UPLOADS, "windows") and "environment:" in job(name)])
# Google's value for a desktop app stands in the finished app. Only the step that builds gets it: everything else there could read the other keys by name, and asks for none.
steps = re.split(r"^      - ", job("windows"), flags=re.M)
ok("Windows: only the step that builds gets Google's value, and no step another", [step.count("secrets.") for step in steps if "secrets." in step] == [1] and "apps\\windows\\build.ps1" in next(step for step in steps if "secrets.GOOGLE_DOWNLOAD_VALUE" in step) and not re.search(r"secrets\[|toJSON\(|secrets: ", job("windows")))
ok("Windows: a build with that environment proves and writes nothing", line("windows", "permissions") == "{ contents: read }")
ok("Windows: a version that ships has Google sign-in, or there is none", "elseif ($env:GITHUB_EVENT_NAME -eq 'push') { throw" in job("windows"))
ok("nothing else sees a key", {(name, key) for name in jobs if name not in UPLOADS for key in re.findall(r"secrets\.(\w+)", job(name))} == {("android", "FIREBASE_KEY"), ("windows", "GOOGLE_DOWNLOAD_VALUE")})
ok("nothing in this run makes a version public", not re.search(r"reviewSubmission|appStoreVersion|production\"|/tracks/(?!internal\")", flow))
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
    for upload in ("testflight", "google-play"):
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
    ok("a store that says no holds up neither the Mac nor the other store", not any(set(UPLOADS) & behind(name) for name in ("proof", "proof-others", "together")) and "google-play" not in behind("testflight-3") and not {"testflight", "testflight-2", "testflight-3"} & behind("google-play"))

    # The two proofs take exactly the files that were built.
    for name, files in (("The Mac's file is the one that was built", {"MAC": "mac.zip"}), ("The three files are the ones that were built", {"IOS": "ios.zip", "ANDROID": "android.aab", "WINDOWS": "Tiptop-Setup.exe"})):
        if sys.platform == "darwin": tool("sha256sum", "#!/bin/bash\nshift; exec shasum -a 256 --check --strict\n")
        shutil.rmtree(made); made.mkdir()
        for file in files.values(): (made / file).write_text(file)
        sums = {key: sha256(file.encode()).hexdigest() for key, file in files.items()}
        ok(f"{name}: yes", run(name, **sums)[0] == 0)
        for key, file in files.items():
            ok(f"{file} isn't what its job reported", run(name, **sums | {key: "0" * 64})[0] != 0)
            ok(f"{file}: its job reported nothing", run(name, **sums | {key: ""})[0] != 0)
        (made / "more").write_text("x"); ok(f"{name}: one file more", run(name, **sums)[0] != 0)
    shutil.rmtree(made); made.mkdir(); (made / "ios.zip").write_bytes(b"app")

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
        code, said, page = run(name, WORLD=json.dumps(world), ASKED=str(asked_file), TEXT="New\n• Wake a Mac", **{"VERSION": "1.26.1231", "BUILD": "1711"} | env)
        return code, said, page + (try_in / "output").read_text(), [one for one in map(json.loads, asked_file.read_text().splitlines()) if one[0] != "GET"]

    key = subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout"], capture_output=True, text=True, check=True).stdout
    apple = {"KEY": key, "KEY_ID": "ABC", "ISSUER": "me"}
    build = lambda state, **more: {"data": [{"id": "b", "attributes": {"processingState": state, "usesNonExemptEncryption": False, **more}}]}
    none, one = {"data": []}, {"data": [{"id": "x", "attributes": {}}]}
    tiptop = {"data": [{"id": "x", "attributes": {"bundleId": "com.biskremer.tiptop"}}, {"id": "y", "attributes": {"bundleId": "com.biskremer.tiptop.other"}}]}
    good = {"GET /v1/apps?": [tiptop], "GET /v1/betaGroups?": [one], "GET /betaBuildLocalizations": [one], "GET /v1/builds?": [none, none, build("PROCESSING"), build("VALID")],
            "PATCH /betaBuildLocalizations/x": [one], "POST /betaBuildLocalizations": [one], "POST /betaGroups/x/relationships/builds": [one]}
    name = "Send it to TestFlight's internal group"
    code, said, page, asked = send(name, good, **apple)
    ok("Apple: sent once, with the text, to the internal group, and nothing else is changed", code == 0 and [one[0] for one in asked] == ["UPLOAD", "PATCH", "POST"] and "Wake a Mac" in json.loads(asked[1][2])["data"]["attributes"]["whatsNew"] and "went=sent" in page, said)
    ok("Apple: the key doesn't stay behind", not (try_in / "temp/iphone/upload.p8").exists())
    code, said, _, asked = send(name, good | {"GET /v1/builds?": [build("VALID")]}, **apple)
    ok("Apple: started again, it isn't sent twice", code == 0 and "UPLOAD" not in [one[0] for one in asked], said)
    send(name, good | {"GET /v1/builds?": [build("VALID")]}, **apple | {"VERSION": "1.27.0105"})
    ok("Apple: asked for 1.27.0105 with the zero and without it", "=1.27.0105%2C1.27.105" in asked_file.read_text())
    ok("Apple: a group that gets every build by itself", [one[0] for one in send(name, good | {"GET /v1/betaGroups?": [{"data": [{"id": "x", "attributes": {"hasAccessToAllBuilds": True}}]}]}, **apple)[3]] == ["UPLOAD", "PATCH"])
    ok("Apple: an open question about encryption is told", "asks about encryption" in send(name, good | {"GET /v1/builds?": [build("VALID", usesNonExemptEncryption=None)]}, **apple)[2])
    for what, world in {"no internal group": {"GET /v1/betaGroups?": [none]}, "a key that Apple doesn't know": {"GET /v1/apps?": [401]}, "a key that doesn't see Tiptop": {"GET /v1/apps?": [none]}}.items():
        code, _, _, asked = send(name, good | world, **apple)
        ok(f"Apple: {what} stops it before anything is sent", code != 0 and not asked)
    ok("Apple: a key that may not write the text is red", send(name, good | {"PATCH /betaBuildLocalizations/x": [403]}, **apple)[0] != 0)
    ok("Apple: a file that Apple refuses is red", send(name, good | {"GET /v1/builds?": [none, build("INVALID")]}, **apple)[0] != 0)
    ok("Apple: an upload that breaks off is red", send(name, good, ALTOOL_FAILS="1", **apple)[0] != 0)

    (try_in / "temp/signed.aab").write_bytes(b"bundle")
    google = {"PROVIDER": "projects/1/providers/github", "UPLOADER": "up@example.com", "ACTIONS_ID_TOKEN_REQUEST_URL": "https://github.example/token?x=1", "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "t"}
    good = {"GET github.example": [{"value": "g"}], "POST sts.googleapis.com": [{"access_token": "s"}], "POST generateAccessToken": [{"accessToken": "a"}], "GET /tracks/": [{"releases": [{"versionCodes": ["1680"]}]}],
            "GET /bundles": [{"bundles": [{"versionCode": 1680}]}], "POST /upload/": [{"versionCode": 1711}], "PUT /tracks/": [{}], "POST :commit": [{}], "POST /edits": [{"id": "e"}]}
    name = "Send it to Google Play's internal test"
    tracks = lambda: {track for one in map(json.loads, asked_file.read_text().splitlines()) for track in re.findall(r"/tracks/(\w+)", one[1])}
    commits = lambda asked: [one for one in asked if ":commit" in one[1]]
    code, said, page, asked = send(name, good, **google)
    release = json.loads(asked[-2][2])
    ok("Google: sent to the testers, with the text, and no other track is touched", code == 0 and tracks() == {"internal"} and release["track"] == "internal" and "Wake a Mac" in release["releases"][0]["releaseNotes"][0]["text"] and release["releases"][0]["versionCodes"] == ["1711"] and "went=sent" in page, said)
    ok("Google: all of it at once, and no word about countries", release["releases"][0]["status"] == "completed" and set(release["releases"][0]) == {"name", "versionCodes", "status", "releaseNotes"} and set(release) == {"track", "releases"})
    ok("Google: a version in review isn't taken back", asked[-1][1].endswith(":commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW"))
    code, said, page, _ = send(name, good | {"POST :commit": [-400]}, **google)
    ok("Google: a public version is in review, and nothing else goes in: it says so, and isn't red", code == 0 and "went=waits" in page and "isn't there yet" in page, said)
    ok("Google: the first version of the track", send(name, good | {"GET /tracks/": [404]}, **google)[0] == 0)
    code, said, _, asked = send(name, good | {"GET /bundles": [{"bundles": [{"versionCode": 1711}]}]}, **google)
    ok("Google: started again, the bundle isn't sent twice", code == 0 and not [one for one in asked if "/upload/" in one[1]], said)
    code, said, page, asked = send(name, good | {"GET /tracks/": [{"releases": [{"versionCodes": ["1711"]}]}]}, **google)
    ok("Google: there already", code == 0 and not commits(asked) and "went=sent" in page, said)
    for what, world in {"a newer build is there already": {"GET /tracks/": [{"releases": [{"versionCodes": ["1712"]}]}]}, "Google doesn't let this job in": {"POST sts.googleapis.com": [403]},
                        "the wrong upload key": {"POST /upload/": [403]}, "another build in the bundle": {"POST /upload/": [{"versionCode": 9}]}}.items():
        code, _, _, asked = send(name, good | world, **google)
        ok(f"Google: {what}, and nobody gets anything", code != 0 and not commits(asked))

    # The page at the end.
    for what, changed, words in (("not set up yet", {"IPHONE": "off", "ANDROID": "off"}, "setup for it isn't done yet"), ("sent", {}, "TestFlight: sent to the testers"), ("Google is busy", {"ANDROID": "waits"}, "not sent yet"), ("failed", {"IPHONE": "failed"}, "NOT sent"), ("by hand", {"GITHUB_EVENT_NAME": "workflow_dispatch"}, "nothing was tested, signed or sent")):
        code, said, page = run("Where everything went", **{"VERSION": "1.26.1231", "BUILD": "1711", "RELEASE": "yes", "GITHUB_EVENT_NAME": "push", "MAC": "success", "OTHERS": "success", "TOGETHER": "success", "BUILT": "Mac yes\niPhone yes\nAndroid yes\nWindows yes\n", "IPHONE": "sent", "ANDROID": "sent"} | changed)
        ok(f"the page says: {what}", code == 0 and words in page, said)
    # The Mac goes on alone. What is missing is named, and that the others stay too.
    gone = {"OTHERS": "skipped", "TOGETHER": "skipped", "IPHONE": "failed", "ANDROID": "failed"}
    for what, changed, right, wrong in (("two didn't build", gone | {"BUILT": "Mac yes\niPhone yes\nAndroid no\nWindows no\n"}, ("NOT built: Android, Windows", "Mac: the signer takes it", "iPhone, Android and Windows: NOT sent, none", "a higher number"), ("all four are built", "sent to the testers")),
                                        ("the Mac didn't build", gone | {"MAC": "skipped", "BUILT": "Mac no\niPhone yes\nAndroid yes\nWindows yes\n"}, ("NOT built: Mac", "Mac: NOT sent"), ("the signer takes",)),
                                        ("the tests are red", gone | {"MAC": "skipped"}, ("NOT all through", "Mac: NOT sent"), ("the signer takes",))):
        code, said, page = run("Where everything went", **{"VERSION": "1.26.1231", "BUILD": "1711", "RELEASE": "yes", "GITHUB_EVENT_NAME": "push", "BUILT": "Mac yes\niPhone yes\nAndroid yes\nWindows yes\n", "MAC": "success"} | changed)
        ok(f"the page says: {what}", code == 0 and all(one in page for one in right) and not any(one in page for one in wrong), said)
finally: shutil.rmtree(try_in)
sys.exit(f"{len(failed)} wrong: {'; '.join(failed)}" if failed else 0)
