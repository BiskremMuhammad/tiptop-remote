"""Measures where each device is in its pictures, for the Android app: python3 edges.py
Needs Pillow. Run it after pack.py. A test in the app fails when a picture was changed since.
A line for each style: left, top, right and bottom at rest; the middle and the bottom once it faces you; and a hash of the two pictures.
All as fractions of the picture. The shadow isn't in the pictures, the app draws it.
"""
import glob, hashlib, os
from PIL import Image
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../..")
PICTURES, OUT = f"{ROOT}/apps/mac/Resources/Devices", f"{ROOT}/apps/android/app/src/main/assets/edges.txt"

def box(path):
    alpha = Image.open(path).convert("RGBA").getchannel("A")
    left, top, right, bottom = alpha.point(lambda a: 255 if a > 127 else 0).getbbox()
    return left / alpha.width, top / alpha.height, right / alpha.width, bottom / alpha.height

lines = []
for rest in sorted(glob.glob(f"{PICTURES}/*-00.webp")):
    front = rest.replace("-00.", "-15.")
    left, _, right, bottom = box(front)
    numbers = " ".join(f"{n:.4f}" for n in (*box(rest), (left + right) / 2, bottom))
    print(name := os.path.basename(rest)[:-8], numbers)
    lines.append(f"{name} {numbers} {hashlib.sha256(open(rest, 'rb').read() + open(front, 'rb').read()).hexdigest()[:16]}\n")
os.makedirs(os.path.dirname(OUT), exist_ok=True)
open(OUT, "w").writelines(lines)
