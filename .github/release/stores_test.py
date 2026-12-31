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
    now = {"event": "push", "ref": "refs/heads/main", "proof": "success", "cancelled": False, "IPHONE": "on", "ANDROID": "on", "notices": "yes",
           "first": "success", "began": "yes"} | changed
    words = line(name, "if").removeprefix("${{ ").removesuffix(" }}")
    before = {"testflight-2": "testflight", "testflight-3": "testflight-2"}.get(name, "-")
    for word, value in {"!cancelled()": not now["cancelled"], "github.event_name": now["event"], "github.ref": now["ref"], "needs.proof.result": now["proof"], "vars.IPHONE": now["IPHONE"],
                        "vars.ANDROID": now["ANDROID"], "needs.android.outputs.notices": now["notices"], f"!needs.{before}.outputs.began": not now["began"], f"needs.{before}.result": now["first"]}.items():
        words = words.replace(word, repr(value))
    words = re.sub(r"contains\(fromJSON\('(.*?)'\), (.*?)\)", r"(\2 in \1)", words)
    if re.search(r"needs\.|vars\.|github\.|cancelled\(", words): sys.exit(f"{name} asks for something that this test doesn't know: {words}")
    return bool(eval(words.replace("&&", "and").replace("||", "or")))


for name, switch in (("testflight", "IPHONE"), ("google-play", "ANDROID")):
    ok(f"{name}: a version that ships is sent", runs(name))
    for what, changed in {"a run by hand": {"event": "workflow_dispatch"}, "another branch": {"ref": "refs/heads/other"}, "no proof": {"proof": "failure"}, "a proof that was left out": {"proof": "skipped"},
                          "a run that was stopped": {"cancelled": True}, "not set up yet": {switch: ""}}.items():
        ok(f"{name}: {what} sends nothing", not runs(name, **changed))
ok("google-play: a bundle without notifications isn't sent", not runs("google-play", notices="no"))
for name in ("testflight-2", "testflight-3"):
    ok(f"{name}: only when the one before got no Mac", runs(name, first="cancelled", began="") and runs(name, first="failure", began=""))
    ok(f"{name}: not after one that began, went well, was left out or stopped", not any((runs(name, first="failure"), runs(name), runs(name, first="skipped", began=""), runs(name, first="cancelled", began="", cancelled=True))))

# Only a text corrected: whats_new.py stops the job "number" (test.sh tries that). What is left is that nothing goes on without it.
needs = {name: re.findall(r"[\w-]+", line(name, "needs")) for name in re.findall(r"^  ([\w-]+):\n", flow[flow.index("\njobs:"):], re.M) if name != "number"}
def behind(name): return {name} | {more for one in needs.get(name, []) for more in behind(one)}
ok("a corrected text: every upload waits for the proof, and that for \"number\", the tests and all builds", all({"proof", "together", "tested", "apple", "android", "windows", "number"} <= behind(name) for name in UPLOADS))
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
                              env={"PATH": f"{tools}:{os.environ['PATH']}", "HOME": str(try_in), "RUNNER_TEMP": str(try_in / "temp"), "GITHUB_STEP_SUMMARY": str(page), "PYTHONPATH": str(tools), "PYTHONIOENCODING": "utf-8", **env})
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
            address, method = request.full_url, request.get_method()
            with open(os.environ["ASKED"], "a") as file: file.write(json.dumps([method, address, request.data.decode("utf-8", "replace") if request.data else ""]) + "\\n")
            for part, replies in world.items():
                wanted, _, piece = part.partition(" ")
                if method == wanted and piece in address:
                    turn = calls[part] = calls.get(part, -1) + 1
                    reply = replies[min(turn, len(replies) - 1)]
                    if isinstance(reply, int): raise urllib.error.HTTPError(address, reply, "no", {}, io.BytesIO(b'{"errors": [{"title": "not you"}], "error": {"message": "not you"}}'))
                    return io.BytesIO(json.dumps(reply).encode())
            raise SystemExit(f"Nobody expected {method} {address}")
        urllib.request.urlopen = answer
    '''))
    tool("xcrun", '#!/bin/bash\necho "[\\"UPLOAD\\", \\"$2 $3\\", \\"\\"]" >>"$ASKED"\n[ -z "$ALTOOL_FAILS" ]\n')
    asked_file = try_in / "asked"
    def send(name, world, **env):
        asked_file.write_text("")
        code, said, page = run(name, WORLD=json.dumps(world), ASKED=str(asked_file), TEXT="New\n• Wake a Mac", VERSION="1.26.1231", BUILD="1711", **env)
        return code, said, page, [one for one in map(json.loads, asked_file.read_text().splitlines()) if one[0] != "GET"]

    key = subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout"], capture_output=True, text=True, check=True).stdout
    apple = {"KEY": key, "KEY_ID": "ABC", "ISSUER": "me"}
    build = lambda state, **more: {"data": [{"id": "b", "attributes": {"processingState": state, "usesNonExemptEncryption": False, **more}}]}
    none, one = {"data": []}, {"data": [{"id": "x", "attributes": {}}]}
    tiptop = {"data": [{"id": "x", "attributes": {"bundleId": "com.biskremer.tiptop"}}, {"id": "y", "attributes": {"bundleId": "com.biskremer.tiptop.other"}}]}
    good = {"GET /v1/apps?": [tiptop], "GET /betaTesters": [one], "GET /v1/betaGroups?": [one], "GET /betaBuildLocalizations": [one], "GET /v1/builds?": [none, none, build("PROCESSING"), build("VALID")],
            "PATCH /betaBuildLocalizations/x": [one], "POST /betaBuildLocalizations": [one], "POST /betaGroups/x/relationships/builds": [one]}
    name = "Send it to TestFlight's internal group"
    code, said, page, asked = send(name, good, **apple)
    ok("Apple: sent once, with the text, to the internal group", code == 0 and [one[0] for one in asked] == ["UPLOAD", "PATCH", "POST"] and "Wake a Mac" in json.loads(asked[1][2])["data"]["attributes"]["whatsNew"] and "internal group only" in page, said)
    ok("Apple: the key doesn't stay behind", not (try_in / "temp/iphone/upload.p8").exists())
    code, said, _, asked = send(name, good | {"GET /v1/builds?": [build("VALID")]}, **apple)
    ok("Apple: started again, it isn't sent twice", code == 0 and "UPLOAD" not in [one[0] for one in asked], said)
    code, _, page, asked = send(name, good | {"GET /betaBuildLocalizations": [403]}, **apple)
    ok("Apple: a key that may not write the text says so, and the version is there", code == 0 and "is empty" in page and asked[-1][0] == "POST")
    ok("Apple: an open question about encryption is told", "asks about encryption" in send(name, good | {"GET /v1/builds?": [build("VALID", usesNonExemptEncryption=None)]}, **apple)[2])
    two = {"data": one["data"] * 2}
    for what, world in {"two people in the group": {"GET /betaTesters": [two]}, "nobody in it": {"GET /betaTesters": [none]}, "a second internal group": {"GET /v1/betaGroups?": [two]}, "a key that Apple doesn't know": {"GET /v1/apps?": [401]}, "a key that doesn't see Tiptop": {"GET /v1/apps?": [none]}}.items():
        code, _, _, asked = send(name, good | world, **apple)
        ok(f"Apple: {what} stops it before anything is sent", code != 0 and not asked)
    ok("Apple: a file that Apple refuses is red", send(name, good | {"GET /v1/builds?": [none, build("INVALID")]}, **apple)[0] != 0)
    ok("Apple: an upload that breaks off is red", send(name, good, ALTOOL_FAILS="1", **apple)[0] != 0)

    (try_in / "temp/signed.aab").write_bytes(b"bundle")
    google = {"PROVIDER": "projects/1/providers/github", "UPLOADER": "up@example.com", "ACTIONS_ID_TOKEN_REQUEST_URL": "https://github.example/token?x=1", "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "t"}
    good = {"GET github.example": [{"value": "g"}], "POST sts.googleapis.com": [{"access_token": "s"}], "POST generateAccessToken": [{"accessToken": "a"}], "GET /tracks/internal": [{"releases": [{"versionCodes": ["1680"]}]}],
            "GET /bundles": [{"bundles": [{"versionCode": 1680}]}], "POST /upload/": [{"versionCode": 1711}], "PUT /tracks/internal": [{}], "POST :commit": [{}], "POST /edits": [{"id": "e"}]}
    name = "Send it to Google Play's internal test"
    code, said, page, asked = send(name, good, **google)
    ok("Google: sent and released, with the text", code == 0 and "Wake a Mac" in json.dumps(json.loads(asked[-2][2]), ensure_ascii=False) and json.loads(asked[-2][2])["releases"][0]["versionCodes"] == ["1711"] and "internal test" in page, said)
    ok("Google: a public version in review isn't taken back", asked[-1][1].endswith(":commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW"))
    ok("Google: no other track is touched", {track for one in asked for track in re.findall(r"/tracks/(\w+)", one[1])} == {"internal"})
    code, said, _, asked = send(name, good | {"GET /bundles": [{"bundles": [{"versionCode": 1711}]}]}, **google)
    ok("Google: started again, the bundle isn't sent twice", code == 0 and not [one for one in asked if "/upload/" in one[1]], said)
    ok("Google: the first version of a track", send(name, good | {"GET /tracks/internal": [404]}, **google)[0] == 0)
    for what, world in {"a newer build is there already": {"GET /tracks/internal": [{"releases": [{"versionCodes": ["1712"]}]}]}, "Google doesn't let this job in": {"POST sts.googleapis.com": [403]},
                        "the wrong upload key": {"POST /upload/": [403]}, "another build in the bundle": {"POST /upload/": [{"versionCode": 9}]}}.items():
        code, _, _, asked = send(name, good | world, **google)
        ok(f"Google: {what}, and nobody gets anything", code != 0 and not [one for one in asked if ":commit" in one[1]])

    # The page at the end.
    for what, changed, words in (("not set up yet", {"IPHONE": "off", "ANDROID": "off"}, "setup for it isn't done yet"), ("sent", {}, "TestFlight: sent"), ("failed", {"IPHONE": "failed"}, "NOT sent"), ("by hand", {"GITHUB_EVENT_NAME": "workflow_dispatch"}, "nothing was signed or sent")):
        code, said, page = run("Where everything went", **{"VERSION": "1.26.1231", "BUILD": "1711", "RELEASE": "yes", "GITHUB_EVENT_NAME": "push", "IPHONE": "sent", "ANDROID": "sent"} | changed)
        ok(f"the page says: {what}", code == 0 and words in page, said)
finally: shutil.rmtree(try_in)
sys.exit(f"{len(failed)} wrong: {'; '.join(failed)}" if failed else 0)
