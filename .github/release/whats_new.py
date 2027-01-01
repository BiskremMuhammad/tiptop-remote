#!/usr/bin/env python3
"""WHATS_NEW.md says what is new in each version, for people. A new version in it is also what ships one: see release.yml and VERSIONING.md.

  whats_new.py text                      the newest version's text for TestFlight and Google Play
  whats_new.py markdown                  the same for GitHub
  whats_new.py name                      the newest version
  whats_new.py ship <commit> <version>   whether this may ship: the newest one is <version>, wasn't in the file at <commit>,
                                         and nothing else changed since. <commit> is main before the push or the merge

Each one first checks the whole file, and stops when something isn't right.
"""
import re, subprocess, sys
from pathlib import Path

FILE, GROUPS = "WHATS_NEW.md", ["New", "Improved", "Fixed"]
HEAD = r"## (\d+\.\d\d\.\d{4})(?: \((\d+)\))?"   # "## 1.27.0105", and "## 1.27.0105 (2)" for a second one on the same day


def read(text):
    """All versions, the newest first: (name, [(group, [point])])."""
    versions = []
    for number, line in enumerate(text.splitlines(), 1):
        def stop(why): sys.exit(f"{FILE}, line {number}: {why}")
        if re.search(r"[^ -~]", line): stop("only plain letters and signs. For a dash take a hyphen (-), and no tabs or emoji.")
        if number == 1:
            if line != "# What's new": stop("the file begins with \"# What's new\".")
        elif not line: continue
        elif line.startswith("## "):
            if not re.fullmatch(HEAD, line): stop("a version looks like \"## 1.27.0105\", with four digits for month and day, or \"## 1.27.0105 (2)\" for a second one on that day.")
            if versions and not order(line[3:]) < order(versions[-1][0]): stop("the newest version stands on top, and each only once.")
            versions.append((line[3:], []))
        elif line.startswith("### "):
            groups = [group for group, _ in versions[-1][1]] if versions else stop("there is no version above this.")
            if line[4:] not in GROUPS: stop(f"the groups are {', '.join(GROUPS)}.")
            if groups and GROUPS.index(line[4:]) <= GROUPS.index(groups[-1]): stop(f"each group only once, in this order: {', '.join(GROUPS)}.")
            versions[-1][1].append((line[4:], []))
        elif line.startswith("- "):
            if not versions or not versions[-1][1]: stop("there is no group above this point.")
            if not line[2:].strip() or line != line.rstrip() or line[2] == " ": stop("a point is \"- \" and its words.")
            if len(line) - 2 > 90: stop(f"this point has {len(line) - 2} letters, and 90 are the most.")
            # At GitHub these would call somebody or become something else.
            if re.search(r"[@<>\[\]`*_#]", line): stop("only words, without @ < > [ ] ` * _ #")
            if "://" in line: stop("no addresses.")
            versions[-1][1][-1][1].append(line[2:])
        else: stop("only versions (##), groups (###) and points (-), each on one line.")
    if not versions: sys.exit(f"{FILE} has no version.")
    for name, groups in versions:
        if not groups: sys.exit(f"{FILE}: {name} says nothing.")
        for group, points in groups:
            if not points: sys.exit(f"{FILE}: \"{group}\" of {name} is empty. Leave it out.")
        # Google Play takes no more.
        if (long := len(plain(groups))) > 500: sys.exit(f"{FILE}: {name} has {long} letters in all, and 500 are the most.")
    return versions


def order(name):
    first, _, second = name.partition(" ")
    return [int(part) for part in first.split(".")] + [int(second.strip("()") or 1)]


def plain(groups): return "\n\n".join("\n".join([group, *(f"• {point}" for point in points)]) for group, points in groups)
def markdown(groups): return "\n\n".join(f"### {group}\n\n" + "\n".join(f"- {point}" for point in points) for group, points in groups)


def git(*words):
    ran = subprocess.run(["git", *words], capture_output=True, text=True)
    if ran.returncode: sys.exit(f"Git couldn't say what was before: {ran.stderr.strip()}")
    return ran.stdout


def ship(name, commit, version):
    if not re.fullmatch(r"[0-9a-f]{40}", commit): sys.exit("That is no commit.")
    git("cat-file", "-e", commit + "^{commit}")
    before = git("show", f"{commit}:{FILE}") if git("ls-tree", commit, "--", FILE) else ""
    if f"## {name}" in before.splitlines():
        sys.exit(f"Nothing ships: {name} was in {FILE} before. Only a new version on top ships. For another one on the same day write \"## {version} (2)\", then (3).")
    if name.split(" ")[0] != version: sys.exit(f"Nothing ships: the newest version in {FILE} is {name}, and today's is {version} (the day in UTC). Put that there.")
    # Main before against main now. So what others merged since the branch began doesn't count.
    others = [path for path in git("diff", "--name-only", "--no-renames", "-z", commit, "HEAD").split("\0") if path not in ("", FILE)]
    if others: sys.exit(f"Nothing ships: a shipping changes only {FILE}, and this changes {len(others)} more, such as {ascii(others[0])}.")
    print(f"{name} ships.")


if __name__ == "__main__":
    what = sys.argv[1:]
    if what not in (["text"], ["markdown"], ["name"]) and not (len(what) == 3 and what[0] == "ship"): sys.exit(__doc__)
    if not Path(FILE).is_file(): sys.exit(f"There is no {FILE} here.")
    name, groups = read(Path(FILE).read_text(encoding="utf-8"))[0]
    sys.stdout.reconfigure(encoding="utf-8")
    if what[0] == "ship": ship(name, *what[1:])
    else: print({"text": plain(groups), "markdown": markdown(groups), "name": name}[what[0]])
