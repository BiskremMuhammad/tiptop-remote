"""Puts the pictures of all parts of look.ps1 into one folder, and fails when a scene is missing or ran twice.
    python3 apps/windows/look-together.py <folder with one folder per part> <how many parts> <new folder>"""
import re
import shutil
import sys
from collections import Counter
from pathlib import Path

parts, count, together = Path(sys.argv[1]), int(sys.argv[2]), Path(sys.argv[3])
together.mkdir()
problems = []
folders = sorted(one for one in parts.glob("*") if one.is_dir())
if len(folders) != count:
    problems.append(f"{len(folders)} parts instead of {count}")

lists, ran, logs, pictures = [], Counter(), {}, Counter()
for folder in folders:
    # Written at the end, so a part that was stopped has none.
    names = folder / "scenes.txt"
    if names.exists():
        lists.append(names.read_text(encoding="utf-8-sig").split())
    else:
        problems.append(f"{folder.name} didn't get to its end")
    log = folder / "log.txt"
    text = log.read_text(encoding="utf-8-sig", errors="replace") if log.exists() else ""
    for scene in re.split(r"^(?=== )", text, flags=re.M)[1:]:
        name = scene.split("\n", 1)[0][3:].strip()
        ran[name] += 1
        logs[name] = logs.get(name, "") + scene
    for name in re.findall(r"^shot (\S+)", text, flags=re.M):
        if not (folder / f"{name}.png").exists():
            problems.append(f"{folder.name} has no picture {name}")
    for file in folder.glob("*"):
        if file.name not in ("log.txt", "scenes.txt"):
            pictures[file.name] += 1
            shutil.copy(file, together)

every = lists[0] if lists else []
if not every or any(one != every for one in lists):
    problems.append("The parts don't know the same scenes")
problems += [f"{name} is there twice" for name, times in Counter(every).items() if times > 1]
problems += [f"{name} didn't run" for name in every if not ran[name]]
problems += [f"{name} ran {times} times" for name, times in ran.items() if times > 1]
problems += [f"{name} isn't in the list" for name in ran if name not in every]
problems += [f"The picture {name} was taken by {times} parts" for name, times in pictures.items() if times > 1]

order = [name for name in every if name in logs] + [name for name in logs if name not in every]
(together / "log.txt").write_text("".join(logs[name] for name in order), encoding="utf-8")
print(f"{len(every)} scenes, {sum(ran.values())} ran, {sum(name.endswith('.png') for name in pictures)} pictures")
if problems:
    sys.exit("\n".join(problems))
