"""Turns the renders into what the apps use: pictures/ and the numbers in place.json.
python3 pack.py RENDER_DIR
Needs Pillow and numpy. place.js is place.json for index.html, which opens without a server.
"""
import glob, json, os, sys, numpy as np
from PIL import Image
HERE = os.path.dirname(os.path.abspath(__file__)); SRC, OUT = sys.argv[1] + "/", HERE + "/pictures/"; DEVICES = HERE + "/../../apps/mac/Resources/Devices/"
names = [f"{kind}-{i:02d}" for kind in ("dark", "lit") for i in range(16)] + ["own"]; tips = json.load(open(SRC + "tips.json"))
pics = [Image.open(f"{SRC}{n}.png").convert("RGBA") for n in names]; w, h = pics[0].size
# One box for all, so that they lie exactly on each other
a = np.max([np.asarray(p)[..., 3] for p in pics], 0); y, x = np.nonzero(a > 2); box = (max(0, int(x.min()) - 4), max(0, int(y.min()) - 4), min(w, int(x.max()) + 5), min(h, int(y.max()) + 5))
for f in glob.glob(OUT + "*"): os.remove(f)
os.makedirs(OUT, exist_ok=True)
for n, p in zip(names, pics): p.crop(box).save(f"{OUT}{n}.webp", quality=90, method=6, alpha_quality=95)
where = []                                     # where the point itself is in each picture: its highest spot at the left
for p in pics: m = np.asarray(p.crop(box))[..., 3] > 128; top = int(np.nonzero(m.any(1))[0][0]); col = np.nonzero(m[top + 3])[0]; where.append([round(float(col.mean()) / (box[2] - box[0]), 4), round((top + 1) / (box[3] - box[1]), 4)])
size = lambda q: abs(sum(q[i][0] * q[(i + 1) % 4][1] * .8 - q[(i + 1) % 4][0] * q[i][1] * .8 for i in range(4))) / 2
screens, faces, floor = {}, {}, json.load(open(DEVICES + "floor.json"))
for style, all_ in json.load(open(DEVICES + "screens.json")).items():
    quads = [[p[0:2], p[-4:-2], p[-2:], p[2:4]] for p in (one["points"][0] for one in all_)]          # top left, top right, bottom right, bottom left
    best = max(quads, key=lambda q: (round(size(q), 2), q[1][0])); edge = max(q[1][0] for q in quads if q[0][1] < best[2][1])   # the biggest; of two equal ones the right one
    faces[style] = [dict(points=one["points"][0], ratio=one["ratio"], corner=one["corner"]) for one in all_]
    screens[style] = dict(screen=best, all=quads, edge=round(edge, 4), floor=floor[style][0])
text = json.dumps(dict(ratio=round((box[2] - box[0]) / (box[3] - box[1]), 4), tips=where, styles=screens, faces=faces), separators=(",", ":"))
open(HERE + "/place.json", "w").write(text + "\n"); open(HERE + "/place.js", "w").write("const POINTER=" + text + "\n"); print(box, where[0], where[15], where[-1], sum(map(os.path.getsize, glob.glob(OUT + "*"))) // 1000, "KB")
