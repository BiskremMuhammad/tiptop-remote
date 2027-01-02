"""Renders the Tiptop device objects.
blender -b --factory-startup -P render.py -- OUT_DIR WIDTH SAMPLES [device[-shape]:finish[:turn] ...]
Each device type has 5 shapes and 5 finishes (SHAPES, FINISH): 25 styles per type.
"turn" renders the device rotating to face the camera (first and last frame at 1.5x WIDTH, because they stay on screen),
and saves where its screen ends up. Frames that already exist are skipped, so a stopped run can be continued.
"""
import bpy, bmesh, json, math, sys, os, numpy as np
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Vector
args = sys.argv[sys.argv.index("--") + 1:]
OUT, WIDTH, SAMPLES = args[0], int(args[1]), int(args[2])
JOBS = [a.split(":") for a in args[3:]] or [["desktop", "bronze"], ["laptop", "graphite"], ["tower", "bronze"]]

# finish: body colour (linear), roughness, metallic, wallpaper stops
FINISH = {
    "bronze":   ((0.36, 0.235, 0.155), .30, 1, "ember"),
    "graphite": ((0.16, 0.152, 0.15), .32, 1, "dusk"),
    "sand":     ((0.66, 0.565, 0.46), .30, 1, "ember"),
    "ceramic":  ((0.78, 0.74, 0.69), .22, 0, "dusk"),
    "olive":     ((0.15, 0.148, 0.105), .34, 1, "olive"),
}
WALL = {  # sRGB, dark to light
    "ember": ["#120C0B", "#3A1C17", "#7A3B2A", "#C27A52", "#EBC7A0"],
    "dusk":  ["#0E1014", "#232833", "#56505A", "#A9826F", "#E6CDB4"],
    "olive":  ["#100F0B", "#2A291E", "#5E5A3E", "#B39A6A", "#EBDAB4"],
}

def srgb(h): return np.array([int(h[i:i+2], 16) / 255 for i in (1, 3, 5)])

def wallpaper(name, w=1280, h=800):
    y, x = np.mgrid[0:h, 0:w]; x = x / w * 1.6; y = y / h
    p = x * .9 + y * 1.25
    for a, b, c, f in ((.23, 2.1, 1.3, .4), (.12, 3.4, -2.6, 1.9), (.05, 6.1, 4.2, .7)):
        p = p + a * np.sin(b * x + c * y + f + 1.6 * p)
    fold = (p * 1.35) % 1.0
    v = np.where(fold < .86, (fold / .86) ** 1.7, 1 - ((fold - .86) / .14) ** .8)   # long ramp, soft crease
    v = np.clip(v * (.35 + .65 * (1 - y) * .6 + .4 * x / 1.6), 0, 1)
    stops = np.stack([srgb(c) for c in WALL[name]]); t = v * (len(stops) - 1)
    i = np.clip(t.astype(int), 0, len(stops) - 2); k = (t - i)[..., None]; k = k * k * (3 - 2 * k)
    rgb = stops[i] * (1 - k) + stops[i + 1] * k
    img = bpy.data.images.new(name, w, h); px = np.ones((h, w, 4), np.float32); px[..., :3] = rgb
    img.pixels.foreach_set(px.ravel()); img.pack(); return img

def material(name, color, rough, metal, coat=0.0, emit=None):
    m = bpy.data.materials.new(name); m.use_nodes = True; n = m.node_tree; b = n.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1); b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal; b.inputs["Coat Weight"].default_value = coat; b.inputs["Coat Roughness"].default_value = .04
    if emit:
        t = n.nodes.new("ShaderNodeTexImage"); t.image = emit
        n.links.new(t.outputs["Color"], b.inputs["Emission Color"]); b.inputs["Emission Strength"].default_value = .95
    return m

def slab(name, w, h, t, r, mat, edge=.02, parent=None, loc=(0, 0, 0), rot=(0, 0, 0), uv=False):
    """Rounded rectangle w x h in local XY, thickness t along +Z, soft edges."""
    bm = bmesh.new(); pts = []
    for cx, cy, a0 in ((w/2-r, h/2-r, 0), (-w/2+r, h/2-r, 90), (-w/2+r, -h/2+r, 180), (w/2-r, -h/2+r, 270)):
        for i in range(17):
            a = math.radians(a0 + i * 90 / 16); pts.append(bm.verts.new((cx + r * math.cos(a), cy + r * math.sin(a), 0)))
    f = bm.faces.new(pts)
    if t:
        top = bmesh.ops.extrude_face_region(bm, geom=[f])["geom"]
        bmesh.ops.translate(bm, vec=(0, 0, t), verts=[v for v in top if isinstance(v, bmesh.types.BMVert)])
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    if uv:
        l = bm.loops.layers.uv.new()
        for face in bm.faces:
            for loop in face.loops: loop[l].uv = (loop.vert.co.x / w + .5, loop.vert.co.y / h + .5)
    me = bpy.data.meshes.new(name); bm.to_mesh(me); bm.free(); o = bpy.data.objects.new(name, me); bpy.context.collection.objects.link(o)
    me.materials.append(mat); o.location = loc; o.rotation_euler = rot; o.parent = parent
    for p in me.polygons: p.use_smooth = True
    if t:
        b = o.modifiers.new("soft edge", "BEVEL"); b.width = min(edge, t * .49); b.segments = 5; b.limit_method = "ANGLE"; b.angle_limit = math.radians(50); b.harden_normals = True
    return o

def empty(loc=(0, 0, 0), rot=(0, 0, 0), parent=None):
    o = bpy.data.objects.new("group", None); bpy.context.collection.objects.link(o); o.location = loc; o.rotation_euler = rot; o.parent = parent; return o

def display(root, w, h, t, r, body, glass, screen, bezel=.07):
    slab("back", w, h, t, r, body, .03, root)
    slab("glass", w - .03, h - .03, .012, r - .012, glass, .005, root, (0, 0, t - .002))
    slab("screen", w - 2 * bezel, h - 2 * bezel, 0, r - bezel * .75, screen, 0, root, (0, 0, t + .0125), uv=True)

def disc(name, d, t, mat, loc, rot=(0, 0, 0), edge=.01): return slab(name, d, d, t, d / 2 - .001, mat, edge, None, loc, rot)

def ring(d, thick, mat, loc, rot):
    bpy.ops.mesh.primitive_torus_add(major_radius=d / 2, minor_radius=thick, major_segments=96, minor_segments=12, location=loc, rotation=rot)
    o = bpy.context.object; o.data.materials.append(mat); bpy.ops.object.shade_smooth()

UP, SIDE = (math.radians(90), 0, 0), (math.radians(90), 0, math.radians(-90))

def desktop(M, shape):
    body, dark = M[0], M[3]
    def stand(z): return empty((0, 0, z), (math.radians(87), 0, 0))
    def neck(w=1.15): slab("neck", w, 1.75, .07, .05, body, .02, None, (0, .34, .86), (math.radians(80), 0, 0))
    if shape == "studio":
        display(stand(2.42), 5.3, 3.15, .11, .17, *M[:3]); neck(); slab("foot", 1.75, 1.35, .06, .12, body, .02, None, (0, .05, 0)); return 2.05
    if shape == "frame":    # all-in-one: a coloured frame with a chin
        d = stand(2.55); slab("back", 5.2, 3.7, .13, .2, body, .035, d)
        slab("glass", 4.92, 2.88, .008, .1, M[1], .003, d, (0, .27, .128)); slab("screen", 4.84, 2.8, 0, .07, M[2], 0, d, (0, .27, .1365), uv=True)
        neck(1.35); slab("foot", 1.6, 1.3, .06, .1, body, .02, None, (0, .05, 0)); return 2.15
    if shape == "wide":     # ultrawide on two slim feet
        display(stand(2.1), 6.9, 2.95, .12, .15, *M[:3], .06); neck(.8)
        for a in (-1, 1): slab("foot", .2, 1.9, .06, .09, body, .02, None, (a * .72, -.22, 0), (0, 0, math.radians(a * 38)))
        return 1.75
    if shape == "round":    # slim screen, round post and foot
        display(stand(2.6), 5.0, 2.98, .07, .26, *M[:3], .06)
        disc("post", .2, 2.3, body, (0, .22, .03)); disc("foot", 1.7, .06, body, (0, .05, 0), edge=.02); return 2.15
    d = stand(2.42); display(d, 4.7, 2.85, .1, .16, *M[:3])   # "duo": a screen with a small computer beside it
    d.location.x = -.45
    slab("neck", .95, 1.75, .07, .05, body, .02, None, (-.45, .34, .86), (math.radians(80), 0, 0)); slab("foot", 1.5, 1.25, .06, .12, body, .02, None, (-.45, .05, 0))
    slab("box", 1.35, 1.35, .62, .3, body, .05, None, (1.75, -.55, .05)); slab("feet", 1.1, 1.1, .05, .24, dark, .01, None, (1.75, -.55, 0))
    for i in range(2): slab("port", .13, .045, .01, .0224, dark, .001, None, (1.5 + i * .22, -1.219, .3), UP)
    disc("light", .045, .006, M[6], (2.15, -1.222, .3), UP, 0); return 1.95

def laptop(M, shape):
    body, glass, screen, dark, key = M[:5]
    W, D, T, R, lid, angle = {"classic": (4.5, 3.05, .115, .2, .07, 72), "slim": (4.3, 2.8, .07, .3, .045, 70), "pro": (5.0, 3.35, .18, .16, .08, 73),
                              "power": (5.2, 3.3, .2, .1, .09, 74), "fold": (4.25, 2.72, .05, .16, .1, 69)}[shape]
    fold, power = shape == "fold", shape == "power"
    soft = material("fabric", tuple(c * .3 for c in body.diffuse_color[:3]), .85, 0) if fold else body
    slab("base", W, D, T, R, soft, min(.035, T * .3))
    top = T - .001; ky = D / 2 - 1.005 - (.12 if power else 0); kx = -.42 if power else 0
    slab("well", 3.95, 1.42, .004, .06, dark, .001, None, (kx, ky, top))
    for r, n in enumerate((14, 14, 13, 12)):
        s = 3.86 / n
        for i in range(n): slab("key", s - .045, .225, .014, .035, key, .006, None, (kx - 1.93 + s * (i + .5), ky + .55 - r * .272, top + .003))
    x = kx - 1.93
    for w in (.27, .27, .27, .34, 1.45, .34, .27, .27, .38): slab("key", w - .045, .225, .014, .035, key, .006, None, (x + w / 2, ky - .538, top + .003)); x += w
    pad = min(.92, D / 2 + ky - .71 - .24); slab("trackpad", 1.7 if shape == "pro" else 1.6, pad, .003, .06, M[5] if not fold else dark, .001, None, (kx, -D / 2 + .1 + pad / 2, top))
    if shape == "pro":      # speaker grilles
        for a in (-1, 1):
            for i in range(3):
                for j in range(26): disc("hole", .028, .002, dark, (a * (2.12 + i * .075), ky + .66 - j * .0525, top), edge=0)
    if power:               # number pad, light bar and rear vents
        slab("well", .86, 1.42, .004, .06, dark, .001, None, (2.07, ky, top))
        for r in range(5):
            for i in range(3): slab("key", .225, .225, .014, .035, key, .006, None, (1.8 + i * .27, ky + .55 - r * .272, top + .003))
        slab("shelf", W - .5, .42, T * .92, .08, dark, .03, None, (0, D / 2 + .12, .004))
        slab("bar", W - .7, .03, .012, .0149, M[6], .001, None, (0, -D / 2 - .004, T * .5), UP)
    hinge = empty((0, D / 2 - .025, T - .005), (math.radians(angle), 0, 0)); h = D * .955 if not fold else D * 1.02
    d = empty((0, h / 2 - .02, 0), (0, 0, 0), hinge); display(d, W, h, lid, R, body, glass, screen, .13 if fold else .055 if shape == "slim" else .075)
    if fold: slab("kickstand", W * .8, h * .56, .03, .1, body, .01, None, (0, D / 2 + .78, .62), (math.radians(118), 0, 0))
    return {"slim": 1.25, "pro": 1.45, "power": 1.45}.get(shape, 1.35)

def tower(M, shape):
    body, glass, screen, dark, key = M[:5]
    if shape == "classic":
        slab("case", 1.75, 3.0, 3.35, .32, body, .07, None, (0, 0, .09)); slab("plinth", 1.5, 2.7, .1, .25, dark, .01)
        slab("front", 1.32, 2.72, .02, .2, dark, .01, None, (0, -1.49, 1.72), UP)
        for i in range(15): slab("fin", .046, 2.56, .075, .022, body, .02, None, (-.575 + 1.15 * i / 14, -1.485, 1.72), UP)
        disc("button", .24, .02, dark, (.45, -1.05, 3.435)); disc("light", .05, .003, M[6], (.45, -1.05, 3.456), edge=0); return 1.75
    if shape == "cube":     # soft cube with a round grille
        slab("case", 2.6, 2.6, 2.6, .5, body, .16, None, (0, 0, .09)); slab("plinth", 2.1, 2.1, .1, .4, dark, .01)
        disc("front", 1.9, .02, dark, (0, -1.29, 1.39), UP)
        for i in range(17):
            z = -.84 + 1.68 * i / 16; w = 2 * math.sqrt(.93 ** 2 - z * z); slab("fin", w, .05, .05, .0249, body, .015, None, (0, -1.295, 1.39 + z), UP)
        disc("light", .05, .004, M[6], (.72, -1.299, .36), UP, 0); return 1.4
    if shape == "glass":    # glass side with three lit fans
        slab("case", 1.75, 3.3, 3.5, .14, body, .05, None, (0, 0, .09)); slab("plinth", 1.5, 3.0, .1, .1, dark, .01)
        slab("side", 3.0, 3.2, .02, .08, glass, .008, None, (-.868, 0, 1.84), SIDE); slab("front", 1.45, 3.2, .02, .08, glass, .008, None, (0, -1.643, 1.84), UP)
        glow = material("glow", (.02, .012, .006), .4, 0); g = glow.node_tree.nodes["Principled BSDF"]
        g.inputs["Emission Color"].default_value = (1, .42, .16, 1); g.inputs["Emission Strength"].default_value = .9
        steel = material("blade", (.07, .066, .062), .38, 1)
        for i in range(3):      # real fans: blades, a hub and one dim ring
            z = .82 + i * 1.02; ring(.9, .011, glow, (0, -1.665, z), UP); disc("hub", .26, .03, M[5], (0, -1.66, z), UP)
            for j in range(9):
                t = math.tau * j / 9; slab("blade", .3, .17, .012, .06, steel, .004, None, (.26 * math.cos(t), -1.664, z + .26 * math.sin(t)), (math.radians(90), -t - .35, 0))
        slab("strip", 2.5, .018, .006, .0089, glow, 0, None, (-.888, 0, .5), SIDE); return 1.8
    if shape == "slim":     # narrow upright computer
        slab("case", .92, 2.9, 3.3, .24, body, .06, None, (0, 0, .1)); slab("foot", 1.5, 2.2, .07, .3, dark, .02)
        slab("slot", .07, 2.3, .012, .034, dark, .003, None, (0, -1.443, 1.95), UP); disc("light", .055, .012, M[6], (0, -1.443, .55), UP, 0)
        return 1.72
    slab("case", 3.0, 3.0, .8, .62, body, .09, None, (0, 0, .07)); disc("plinth", 2.3, .08, dark, (0, 0, 0))   # "mini": small flat box
    for i in range(2): slab("port", .22, .075, .01, .0374, dark, .002, None, (-.75 + i * .36, -1.494, .45), UP)
    disc("light", .06, .006, M[6], (.8, -1.498, .45), UP, 0); ring(.62, .012, M[5], (0, 0, .871), (0, 0, 0)); return .5

SHAPES = {  # shape: how much further away the camera stands
    "desktop": {"studio": 1, "frame": 1.06, "wide": 1.22, "round": 1, "duo": 1},
    "laptop": {"classic": 1, "slim": .97, "pro": 1.09, "power": 1.13, "fold": .97},
    "tower": {"classic": 1, "cube": .92, "glass": 1.06, "slim": .98, "mini": .8},
}
SHIFT = {"laptop": -.13}
CAM = {"desktop": (-17, 7, 13.2), "laptop": (-24, 17, 12.6), "tower": (-33, 13, 11.6)}

def area(loc, target, size, power, color):
    l = bpy.data.lights.new("softbox", "AREA"); l.shape = "RECTANGLE"; l.size, l.size_y = size; l.energy = power; l.color = color
    o = bpy.data.objects.new("softbox", l); bpy.context.collection.objects.link(o); o.location = loc
    o.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()

def ready(s): pass   # other-computer/render.py changes the scene here

def scene(style, finish, turn=False):
    device, _, shape = style.partition("-"); shape = shape or next(iter(SHAPES[device]))
    bpy.ops.wm.read_factory_settings(use_empty=True); s = bpy.context.scene
    color, rough, metal, wall = FINISH[finish]
    M = [material("body", color, rough, metal), material("glass", (.004, .004, .005), .06, 0, 1), material("screen", (0, 0, 0), .45, 0, 0, wallpaper(wall)),
         material("dark", (.012, .011, .011), .5, 0), material("key", (.02, .019, .019), .42, 0), material("pad", tuple(c * .82 for c in color), rough * .85, metal), material("light", (1, .8, .6), .3, 0)]
    M[6].node_tree.nodes["Principled BSDF"].inputs["Emission Color"].default_value = (1, .72, .45, 1); M[6].node_tree.nodes["Principled BSDF"].inputs["Emission Strength"].default_value = 3
    M[0].diffuse_color = (*color, 1)
    mid = globals()[device](M, shape)
    area((-6, -5, 8), (0, 0, 1.5), (7, 7), 620, (1, .95, .89)); area((7, -1.5, 4.5), (0, 0, 1.6), (2.2, 7), 300, (1, .86, .74))
    area((0, 5.5, 7.5), (0, 0, 1.5), (9, 3), 300, (.93, .96, 1)); area((-3.5, -10, 2.5), (0, 0, 1.8), (8, 2), 90, (1, 1, 1))
    w = bpy.data.worlds.new("studio"); s.world = w; w.use_nodes = True; w.node_tree.nodes["Background"].inputs[0].default_value = (.86, .83, .8, 1); w.node_tree.nodes["Background"].inputs[1].default_value = .5
    yaw, pitch, dist = CAM[device]; dist *= SHAPES[device][shape]
    c = bpy.data.cameras.new("cam"); c.lens = 62; o = bpy.data.objects.new("cam", c); bpy.context.collection.objects.link(o); s.camera = o
    def aim(yaw, pitch, t):
        yaw, pitch = math.radians(yaw), math.radians(pitch)
        o.location = t + dist * Vector((math.sin(yaw) * math.cos(pitch), -math.cos(yaw) * math.cos(pitch), math.sin(pitch))); o.rotation_euler = (t - o.location).to_track_quat("-Z", "Y").to_euler()
    start = Vector((0, 0, mid)); aim(yaw, pitch, start)
    r = s.render; r.engine = "CYCLES"; s.cycles.samples = SAMPLES; s.cycles.use_denoising = True; s.cycles.max_bounces = 6
    p = bpy.context.preferences.addons["cycles"].preferences; p.compute_device_type = "METAL"; p.get_devices()
    for d in p.devices: d.use = d.type == "METAL"
    s.cycles.device = "GPU"; r.film_transparent = True; r.resolution_x = WIDTH; r.resolution_y = int(WIDTH * .8); r.resolution_percentage = 100
    ready(s)
    r.image_settings.file_format = "PNG"; r.image_settings.color_mode = "RGBA"; s.view_settings.view_transform = "AgX"; s.view_settings.look = "AgX - Medium High Contrast"
    if not turn:
        r.filepath = os.path.join(OUT, f"{style}-{finish}.png"); bpy.ops.render.render(write_still=True); return
    N = int(os.environ.get("FRAMES", 16)); flat = device == "tower"
    bpy.context.view_layer.update()
    if flat: center, face = start, 5
    else:
        sc = bpy.data.objects["screen"]; pts = [sc.matrix_world @ v.co for v in sc.data.vertices]; center = sum(pts, Vector()) / len(pts)
        face = math.degrees(math.asin((sc.matrix_world.to_3x3() @ Vector((0, 0, 1))).normalized().z))
    for i in range(N):
        k = i / (N - 1); k = k * k * (3 - 2 * k); aim(yaw * (1 - k), pitch + (face - pitch) * k, start.lerp(center, k))
        c.shift_y = SHIFT.get(device, 0) * k  # keeps the laptop's front edge in frame
        w = int(WIDTH * 1.5) if i in (0, N - 1) else WIDTH; r.resolution_x = w; r.resolution_y = int(w * .8)
        r.filepath = os.path.join(OUT, f"{style}-{finish}-{i:02d}.png")
        if not os.path.exists(r.filepath): bpy.ops.render.render(write_still=True)
    if flat: return
    bpy.context.view_layer.update(); q = [world_to_camera_view(s, o, p) for p in pts]; xs, ys = [p.x for p in q], [1 - p.y for p in q]
    json.dump({"x": min(xs), "y": min(ys), "w": max(xs) - min(xs), "h": max(ys) - min(ys)}, open(os.path.join(OUT, f"{style}-screen.json"), "w"))

if __name__ == "__main__":
    for j in JOBS: scene(j[0], j[1], len(j) > 2)
