"""Turns the renders into what the apps use: pictures/ and the numbers in place.json.
python3 pack.py RENDER_DIR
Needs Pillow and numpy. The points of land come from Natural Earth, which is in the public domain. place.js is place.json for index.html, which opens without a server.
"""
import glob, json, os, sys, numpy as np
from PIL import Image
HERE = os.path.dirname(os.path.abspath(__file__)); SRC, OUT = sys.argv[1] + "/", HERE + "/pictures/"

def read(name): a = np.asarray(Image.open(SRC + name + ".png").convert("RGBA")) / 255.; a[..., :3] *= a[..., 3:]; return a
def write(a, name, quality=92):
    a = a.copy(); k = a[..., 3:]; a[..., :3] = np.where(k > 1e-3, a[..., :3] / np.maximum(k, 1e-3), 0)
    Image.fromarray((np.clip(a, 0, 1) * 255 + .5).astype(np.uint8)).save(OUT + name + ".webp", quality=quality, method=6, alpha_quality=95)
def box(alpha): y, x = np.nonzero(alpha[..., 0] > .01); return x.min() - 6, y.min() - 6, x.max() + 7, y.max() + 7
def cut(a, b): return a[b[1]:b[3], b[0]:b[2]]
def glass(both, alone, behind):
    """The glass as one picture to lay over the PC: what one sees through it is its colour, where it floats exactly so."""
    alpha = read(alone)[..., 3:]; a = read(both) - (1 - alpha) * behind; a[..., 3:] = alpha; a[..., :3] = np.clip(a[..., :3], 0, alpha); b = box(alpha); return cut(a, b), b

pc, bare = read("pc"), read("bare"); h, w = pc.shape[:2]; write(pc, "pc"); write(bare, "pc-alone")
front, b = glass("both", "glass", pc); write(front, "glass"); write(cut(read("light"), b), "light", 88)
inside, b2 = glass("both2", "glass2", bare); write(inside, "glass-inside")
for f in sorted(glob.glob(SRC + "other-pc-bronze-*.png")): Image.open(f).save(OUT + "turn-" + f[-6:-4] + ".webp", quality=88, method=6)
part = lambda b: [round(float(v), 5) for v in (b[0] / w, b[1] / h, b[2] / w, b[3] / h)]
place = json.load(open(HERE + "/place.json")); full = json.load(open(SRC + "other-pc-screen.json"))
place.update(json.load(open(SRC + "numbers.json"))); place.update(glass=part(b), glassInside=part(b2), faced=[round(full[k], 5) for k in "xywh"])
land = place.pop("land"); text = json.dumps({**place, "land": land}, separators=(",", ":"))
open(HERE + "/place.json", "w").write(text + "\n"); open(HERE + "/place.js", "w").write("const PLACE=" + text + "\n")
print(len(land), "points,", sum(map(os.path.getsize, glob.glob(OUT + "*"))) // 1000, "KB")
