#!/usr/bin/python3
"""The window of the Mac download: its size, its picture and where the icons are.

Finder keeps this in a file named .DS_Store on the disk image. This writes that
file directly, so making the download needs no other tool and never touches Finder.

  dmg-window.py write <mounted image> <picture on it> <width> <height> <icon size> <name=x,y>...
  dmg-window.py read <.DS_Store>
"""
import ctypes
import getpass
import os
import plistlib
import struct
import sys

PAGE = 4096
SYSTEM = "/System/Library/Frameworks/CoreServices.framework/CoreServices"


def link_to(path):
    """The two kinds of link to the picture that Finder understands: alias and bookmark."""
    cs = ctypes.CDLL(SYSTEM)
    pointer, long = ctypes.c_void_p, ctypes.c_long
    name = os.fsencode(path)

    alias = pointer()
    cs.FSNewAliasFromPath.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32, pointer, pointer]
    cs.FSNewAliasFromPath.restype = ctypes.c_int32
    failed = cs.FSNewAliasFromPath(None, name, 0, ctypes.byref(alias), None)
    if failed or not alias:
        sys.exit(f"no alias for the picture: {failed}")
    cs.GetAliasSize.argtypes, cs.GetAliasSize.restype = [pointer], long
    start = ctypes.cast(alias, ctypes.POINTER(pointer))[0]
    alias_data = ctypes.string_at(start, cs.GetAliasSize(alias))

    cs.CFURLCreateFromFileSystemRepresentation.argtypes = [pointer, ctypes.c_char_p, long, ctypes.c_bool]
    cs.CFURLCreateFromFileSystemRepresentation.restype = pointer
    cs.CFURLCreateBookmarkData.argtypes = [pointer, pointer, ctypes.c_ulong, pointer, pointer, pointer]
    cs.CFURLCreateBookmarkData.restype = pointer
    cs.CFDataGetLength.argtypes, cs.CFDataGetLength.restype = [pointer], long
    cs.CFDataGetBytePtr.argtypes, cs.CFDataGetBytePtr.restype = [pointer], pointer
    url = cs.CFURLCreateFromFileSystemRepresentation(None, name, len(name), False)
    # Without the permissions for this Mac that macOS adds otherwise.
    without_scope = 1 << 29
    mark = cs.CFURLCreateBookmarkData(None, url, without_scope, None, None, None)
    if not mark:
        sys.exit("no bookmark for the picture")
    return alias_data, ctypes.string_at(cs.CFDataGetBytePtr(mark), cs.CFDataGetLength(mark))


def entry(name, key, kind, value):
    letters = name.encode("utf-16-be")
    head = struct.pack(">I", len(letters) // 2) + letters + key + kind
    if kind == b"blob":
        value = struct.pack(">I", len(value)) + value
    return (name.lower(), key), head + value


def store(entries):
    """One page of entries, in the block layout Finder expects (offsets start after 4 bytes)."""
    entries = [data for _, data in sorted(entries)]
    page = struct.pack(">II", 0, len(entries)) + b"".join(entries)
    size = 12
    while 1 << size < len(page):
        size += 1
    top_at, page_at, list_at = 0x20, 1 << size, 0x800
    # Block 0 is the list of blocks, 1 the top of the tree, 2 the page.
    blocks = [list_at | 11, top_at | 5, page_at | size]
    top = struct.pack(">IIIII", 2, 0, len(entries), 1, PAGE)

    used = [(0, 32), (top_at, 32), (list_at, 2048), (page_at, 1 << size)]
    free = {n: [] for n in range(32)}

    def split(at, power):
        inside = [u for u in used if u[0] < at + (1 << power) and at < u[0] + u[1]]
        if not inside:
            free[power].append(at)
        elif not any(u[0] <= at and at + (1 << power) <= u[0] + u[1] for u in inside):
            split(at, power - 1)
            split(at + (1 << (power - 1)), power - 1)

    split(0, 31)
    listed = struct.pack(">II", len(blocks), 0)
    listed += b"".join(struct.pack(">I", b) for b in blocks + [0] * (256 - len(blocks)))
    listed += struct.pack(">I", 1) + b"\x04DSDB" + struct.pack(">I", 1)
    for n in range(32):
        listed += struct.pack(f">I{len(free[n])}I", len(free[n]), *free[n])

    out = bytearray(page_at + (1 << size))
    out[0:32] = b"Bud1" + struct.pack(">III", list_at, 2048, list_at) + bytes.fromhex(
        "0000100c000000870000200b00000000")
    for at, data in ((top_at, top), (list_at, listed), (page_at, page)):
        out[at:at + len(data)] = data
    return struct.pack(">I", 1) + bytes(out)


def read(data):
    """All entries of a .DS_Store, also one that Finder wrote."""
    if data[:8] != b"\0\0\0\1Bud1":
        sys.exit("not a .DS_Store")
    data = data[4:]
    at, = struct.unpack_from(">I", data, 4)
    count, = struct.unpack_from(">I", data, at)
    blocks = struct.unpack_from(f">{count}I", data, at + 8)
    here = at + 8 + 4 * ((count + 255) // 256 * 256)
    names, = struct.unpack_from(">I", data, here)
    here, found = here + 4, {}
    for _ in range(names):
        long = data[here]
        name = data[here + 1:here + 1 + long]
        found[name], = struct.unpack_from(">I", data, here + 1 + long)
        here += 5 + long
    start = lambda block: blocks[block] & ~31
    root, = struct.unpack_from(">I", data, start(found[b"DSDB"]))
    fixed = {b"bool": 1, b"long": 4, b"shor": 4, b"type": 4, b"comp": 8, b"dutc": 8}
    entries = []

    def walk(block):
        here = start(block)
        last, count = struct.unpack_from(">II", data, here)
        here += 8
        for _ in range(count):
            if last:
                child, = struct.unpack_from(">I", data, here)
                walk(child)
                here += 4
            long, = struct.unpack_from(">I", data, here)
            name = data[here + 4:here + 4 + 2 * long].decode("utf-16-be")
            here += 4 + 2 * long
            key, kind = data[here:here + 4], data[here + 4:here + 8]
            here += 8
            size = fixed.get(kind)
            if size is None:
                size, = struct.unpack_from(">I", data, here)
                size *= 2 if kind == b"ustr" else 1
                here += 4
            entries.append((name, key, kind, data[here:here + size]))
            here += size
        if last:
            walk(last)

    walk(root)
    return entries


def write(volume, picture, width, height, icon, places):
    alias, bookmark = link_to(picture)
    window = {
        "WindowBounds": f"{{{{200, 160}}, {{{width}, {height}}}}}",
        "ShowSidebar": False, "ContainerShowSidebar": False, "ShowToolbar": False,
        "ShowTabView": False, "ShowStatusBar": False, "ShowPathbar": False,
    }
    view = {
        "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": alias,
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "arrangeBy": "none", "iconSize": float(icon), "textSize": 13.0, "labelOnBottom": True,
        "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        "showIconPreview": True, "showItemInfo": False,
    }
    pack = lambda values: plistlib.dumps(values, fmt=plistlib.FMT_BINARY)
    entries = [
        entry(".", b"bwsp", b"blob", pack(window)),
        entry(".", b"icvp", b"blob", pack(view)),
        entry(".", b"pBBk", b"blob", bookmark),
        entry(".", b"vSrn", b"long", struct.pack(">I", 1)),
        entry(".", b"vstl", b"type", b"icnv"),
    ]
    for place in places:
        name, _, spot = place.rpartition("=")
        if not os.path.lexists(os.path.join(volume, name)):
            sys.exit(f"{name} is not on the image")
        x, y = map(int, spot.split(","))
        entries.append(entry(name, b"Iloc", b"blob", struct.pack(">IIII", x, y, 0xFFFFFFFF, 0xFFFF0000)))
    data = store(entries)
    if len(read(data)) != len(entries):
        sys.exit("the window file can't be read back")
    # It goes out to everybody. The home folder and the user of this Mac have no place in it.
    for word in ("/Users/", getpass.getuser(), "com.apple.app-sandbox"):
        if any(word.encode(how).lower() in data.lower() for how in ("utf-8", "utf-16-be", "utf-16-le")):
            sys.exit(f"the window file has {word} in it")
    with open(os.path.join(volume, ".DS_Store"), "wb") as file:
        file.write(data)


def show(path):
    with open(path, "rb") as file:
        for name, key, kind, value in read(file.read()):
            if value[:8] == b"bplist00":
                value = {k: f"<{len(v)} bytes>" if isinstance(v, bytes) else v
                         for k, v in plistlib.loads(value).items()}
            elif key == b"Iloc":
                value = struct.unpack(">II", value[:8])
            elif len(value) > 16:
                value = f"<{len(value)} bytes>"
            print(name, key.decode(), kind.decode(), value)


if __name__ == "__main__":
    if len(sys.argv) > 7 and sys.argv[1] == "write":
        write(sys.argv[2], sys.argv[3], *map(int, sys.argv[4:7]), sys.argv[7:])
    elif len(sys.argv) == 3 and sys.argv[1] == "read":
        show(sys.argv[2])
    else:
        sys.exit(__doc__)
