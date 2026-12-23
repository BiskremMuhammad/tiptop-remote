"""Turns the frames from render.py (turn mode) into the app's pictures.
python3 pack.py RENDER_DIR OUT_DIR
Needs Pillow. Writes {device}-{shape}-{finish}-{00..15}.webp, s-{style}.webp thumbnails and screens.json. Skips what is up to date.
"""
import glob, json, os, sys
from concurrent.futures import ThreadPoolExecutor
from PIL import Image
SRC, OUT = sys.argv[1:3]
os.makedirs(OUT, exist_ok=True)

def one(path):
    name = os.path.basename(path)[:-4]; to = f"{OUT}/{name}.webp"
    if os.path.exists(to) and os.path.getmtime(to) >= os.path.getmtime(path): return
    image = Image.open(path)
    last = name.endswith(("-00", "-15"))
    image.save(to, quality=88 if last else 74, method=5)   # the moving frames are seen for 34 ms each
    if name.endswith("-00"): image.resize((300, 240), Image.LANCZOS).save(f"{OUT}/s-{name[:-3]}.webp", quality=86, method=5)

with ThreadPoolExecutor(3) as pool: list(pool.map(one, glob.glob(f"{SRC}/*-[0-9][0-9].png")))
boxes = {os.path.basename(p)[:-len("-screen.json")]: json.load(open(p)) for p in sorted(glob.glob(f"{SRC}/*-screen.json"))}
json.dump({k: {a: round(b, 5) for a, b in v.items()} for k, v in boxes.items()}, open(f"{OUT}/screens.json", "w"), indent=1)
print(len(glob.glob(OUT + "/*-[0-9][0-9].webp")), "frames,", len(boxes), "screens,", sum(map(os.path.getsize, glob.glob(OUT + "/*"))) // 1_000_000, "MB")
