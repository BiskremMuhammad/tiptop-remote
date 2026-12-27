"""Draws what lies over the wallpaper on the screens of the device pictures: the dock of a Mac, the taskbar of a Windows PC and the side dock of Linux.
python3 bars.py DEVICES_DIR
Needs Pillow. Reads screens.json there and writes bar-{mac|windows|windows-dark|linux}-{ratio}-{corner}.webp for each screen that has a bar.
The apps lay the picture flat over the whole screen and blur nothing. So the glass is a thin, plain colour that the wallpaper shows through.
The icons are nobody's: plain tiles in quiet colours.
"""
import json, sys
from PIL import Image, ImageDraw, ImageFilter

HEIGHT, FINER = 720, 3
SLATE, IVORY, CLAY, SAND, SAGE, GRAPHITE, OCHRE, MAUVE, STEEL = "#6F87A3", "#DAD4CB", "#B07F68", "#C9C2B8", "#75917F", "#50545A", "#C4A676", "#8A7F9C", "#5F7688"
MAC = [SLATE, IVORY, CLAY, SAND, SAGE, GRAPHITE, OCHRE, MAUVE, "#D3CDC5", STEEL]
WINDOWS = ["#6A737D", OCHRE, "#6F9692", CLAY, MAUVE]
LINUX = [CLAY, IVORY, "#85667C", OCHRE, SLATE, SAGE]

def plate(im, box, radius, fill, edge, width, shade, blur):
    """The shadow is only around the glass. Under it, it would make the glass muddy."""
    inside = Image.new("L", im.size); ImageDraw.Draw(inside).rounded_rectangle(box, radius, fill=255)
    shadow = inside.filter(ImageFilter.GaussianBlur(blur)).point(lambda v: v * shade // 255); shadow.paste(0, (0, 0), inside)
    im.putalpha(shadow); im.paste(Image.new("RGBA", im.size, fill), (0, 0), inside)
    line = Image.new("RGBA", im.size); ImageDraw.Draw(line).rounded_rectangle(box, radius, outline=edge, width=max(1, round(width))); im.alpha_composite(line)

def tile(im, x, y, size, colour, sign, solid=.92):
    """A little lighter at the top, with a plain sign that is hardly there and means nothing."""
    q = round(size); u = q / 10; t = round(u * .9); base = [int(colour[i:i + 2], 16) for i in (1, 3, 5)]
    fall = Image.new("L", (1, q)); fall.putdata([round(255 * (1.07 - .14 * i / (q - 1)) / 1.07) for i in range(q)]); fall = fall.resize((q, q))
    face = Image.merge("RGB", [fall.point(lambda v, c=c: min(255, round(v / 255 * 1.07 * c))) for c in base])
    mark = Image.new("L", (q, q)); d = ImageDraw.Draw(mark)
    if sign == 0: d.ellipse((2.6 * u, 2.6 * u, 7.4 * u, 7.4 * u), outline=255, width=t)
    if sign == 1:
        for top, end in ((3, 7.4), (4.6, 7.4), (6.2, 5.6)): d.rounded_rectangle((2.6 * u, top * u, end * u, (top + .9) * u), u * .45, fill=255)
    if sign == 2: d.ellipse((3.1 * u, 3.1 * u, 6.9 * u, 6.9 * u), fill=255)
    if sign == 3: d.rounded_rectangle((2.5 * u, 3.2 * u, 7.5 * u, 6.8 * u), u, outline=255, width=t)
    isLight = sum(base) > 3 * 165
    face = Image.composite(Image.new("RGB", (q, q), (40, 34, 30) if isLight else (255, 250, 245)), face, mark.point(lambda v: round(v * (.20 if isLight else .28))))
    shape = Image.new("L", (q, q)); ImageDraw.Draw(shape).rounded_rectangle((0, 0, q - 1, q - 1), size * .25, fill=round(255 * solid))
    face.putalpha(shape); layer = Image.new("RGBA", im.size); layer.paste(face, (round(x), round(y))); im.alpha_composite(layer)

def mac(im, w, h, corner):
    """Dark, clear glass. Not black: a warm dark grey lifts a black wallpaper a little and calms a bright one."""
    k = min(1, w / h); s, gap, pad, rest = (v * h * k for v in (.052, .0115, .0105, .026)); n = len(MAC)     # `rest`: around the line before the last two
    length = n * s + (n - 2) * gap + rest + 2 * pad; high = s + 2 * pad; x = (w - length) / 2; y = h - .016 * h - high
    plate(im, (x, y, x + length, y + high), s * .27 + pad, (52, 45, 42, 128), (255, 255, 255, 58), .0022 * h, 80, .014 * h)
    x += pad
    for i, colour in enumerate(MAC):
        if i == n - 2:
            x += rest - gap; middle = x - rest / 2; line = Image.new("RGBA", im.size)
            ImageDraw.Draw(line).rounded_rectangle((middle - .0011 * h, y + pad * 1.6, middle + .0011 * h, y + high - pad * 1.6), 2, fill=(255, 255, 255, 70)); im.alpha_composite(line)
        tile(im, x, y + pad, s, colour, i % 4); x += s + gap

def unit(w, h): return min(w, h) / 1000

def windows(im, w, h, corner, dark=False):
    """The colours of the bar are those that a PC draws its Start sign on: PROTOCOL.md."""
    u = unit(w, h); high = 108 * u; s, gap = 66 * u, 26 * u; n = len(WINDOWS); x = (w - n * s - (n - 1) * gap) / 2; y = h - high; clear = corner * h * .45
    plate(im, (-50, y, w + 50, h + 50), 0, (32, 35, 39, 242) if dark else (232, 237, 244, 242), (74, 80, 88, 255) if dark else (120, 135, 155, 255), 2.5 * u, 90, 20 * u)
    d = ImageDraw.Draw(im)
    for i, colour in enumerate(WINDOWS): left = x + i * (s + gap); d.rounded_rectangle((left, y + (high - s) / 2, left + s, y + (high + s) / 2), s * .18, fill="#8D99A6" if dark and i == 0 else colour)
    if w > h:
        for i, length in enumerate((76, 56)): d.rounded_rectangle((w - (40 + length) * u - clear, y + (35 + i * 25) * u, w - 40 * u - clear, y + (46 + i * 25) * u), 5 * u, fill="#DDE3EA" if dark else "#3A4656")

def linux(im, w, h, corner):
    u = unit(w, h); top, side = 60 * u, 96 * u; clear = corner * h * .45; dark = (24, 20, 24, 236); d = ImageDraw.Draw(im)
    d.rectangle((0, 0, w, top), fill=dark); d.rectangle((0, top, side, h), fill=dark)
    line = Image.new("RGBA", im.size); ImageDraw.Draw(line).line([(side, h), (side, top), (w, top)], fill=(255, 255, 255, 62), width=max(1, round(2.5 * u))); im.alpha_composite(line)
    d = ImageDraw.Draw(im); a, b = top / 2 - 7 * u, top / 2 + 7 * u
    d.rounded_rectangle((w / 2 - 64 * u, a, w / 2 + 64 * u, b), 7 * u, fill="#DAD4CB"); d.rounded_rectangle((28 * u + clear, a, 100 * u + clear, b), 7 * u, fill="#A39C96")
    for i in range(3): d.ellipse((w - clear - (42 + i * 34) * u, top / 2 - 9 * u, w - clear - (24 + i * 34) * u, top / 2 + 9 * u), fill="#DAD4CB")
    s, gap = 56 * u, 20 * u
    for i, colour in enumerate(LINUX): y = top + 22 * u + i * (s + gap); d.rounded_rectangle(((side - s) / 2, y, (side + s) / 2, y + s), s * (.5 if i % 2 else .27), fill=colour)

DRAW = {"mac": mac, "windows": windows, "windows-dark": lambda *a: windows(*a, dark=True), "linux": linux}

def bar(name, ratio, corner):
    h = HEIGHT * FINER; w = round(h * ratio); im = Image.new("RGBA", (w, h)); DRAW[name](im, w, h, corner)
    return im.resize((round(w / FINER), HEIGHT), Image.LANCZOS)

if __name__ == "__main__":
    folder = sys.argv[1]; screens = {s["bar"]: s for shape in json.load(open(f"{folder}/screens.json")).values() for s in shape if s["bar"]}
    for fits, s in screens.items():
        for name in DRAW: bar(name, s["ratio"], s["corner"]).save(f"{folder}/bar-{name}-{fits}.webp", quality=88, method=5)
    print(len(screens) * len(DRAW), "bars")
