"""Renders "Another computer": a dark PC and the glass globe that floats in front of it.
blender -b -t 4 --factory-startup -P render.py -- OUT_DIR [part ...]
Uses the light, camera and parts of ../devices/render.py. The points of land come from place.json.
Then: python3 pack.py OUT_DIR
"""
import sys, os, json
HERE = os.path.dirname(os.path.abspath(__file__)); DEVICES = os.path.join(HERE, "../devices/render.py")
mine = sys.argv[sys.argv.index("--") + 1:]; sys.argv = ["--", mine[0], "1400", "200"]
__name__ = "other computer"; exec(compile(open(DEVICES).read(), DEVICES, "exec"))
import mathutils
V, GOLD, NIGHT = Vector, (.62, .33, .17), (.105, .070, .052)
PLACE = json.load(open(os.path.join(HERE, "place.json"))); COUNT, LAND, DOT, POINT = PLACE["count"], np.array(PLACE["land"]), PLACE["dot"], PLACE["light"]
WIDE, HIGH, R = 5.7, 3.3, .98                       # the screen, and the globe's radius
HOME, GOAL = (1.55, -1.72, 1.49), (1.1, 0, 2.15)     # where the globe floats, and where it goes into the screen
PARTS = {"whole": "everything in one picture, to compare", "pc": "the PC in the globe's light and shadow", "bare": "the PC without the globe", "both": "", "glass": "", "both2": "", "glass2": "", "light": "the light on a point, wherever it is", "turn": "the PC with its screen on, turning to face you"}
part = None

def glowing(name, color, power):
    m = material(name, (0, 0, 0), .5, 0); b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Emission Color"].default_value = (*color, 1); b.inputs["Emission Strength"].default_value = power; return m

def quiet(centre):
    """The screen: nearly off, a low copper glow from the globe's side."""
    m = bpy.data.materials.new("quiet"); m.use_nodes = True; n = m.node_tree; b = n.nodes["Principled BSDF"]; N, L = n.nodes.new, n.links.new
    b.inputs["Base Color"].default_value = (.006, .0045, .004, 1); b.inputs["Roughness"].default_value = .2; b.inputs["Specular IOR Level"].default_value = .5
    where, far, scale, ramp = N("ShaderNodeNewGeometry"), N("ShaderNodeVectorMath"), N("ShaderNodeMapRange"), N("ShaderNodeValToRGB")
    far.operation = "DISTANCE"; far.inputs[1].default_value = centre; scale.inputs[1].default_value = .2; scale.inputs[2].default_value = 4.4
    L(where.outputs["Position"], far.inputs[0]); L(far.outputs["Value"], scale.inputs[0]); L(scale.outputs[0], ramp.inputs[0])
    c = ramp.color_ramp; c.interpolation = "B_SPLINE"; c.elements[0].color = (.42, .135, .052, 1); c.elements[1].color = (.004, .0027, .0023, 1); c.elements.new(.42).color = (.075, .0235, .0115, 1)
    L(ramp.outputs[0], b.inputs["Emission Color"]); b.inputs["Emission Strength"].default_value = 1; return m

def smoked():
    """Smoked glass: light goes straight through, and only the near side reflects."""
    m = bpy.data.materials.new("smoke"); m.use_nodes = True; n = m.node_tree; n.nodes.clear(); N, L = n.nodes.new, n.links.new
    out, mix, clear, gloss, edge = N("ShaderNodeOutputMaterial"), N("ShaderNodeMixShader"), N("ShaderNodeBsdfTransparent"), N("ShaderNodeBsdfGlossy"), N("ShaderNodeLayerWeight")
    clear.inputs[0].default_value = (.50, .345, .26, 1); gloss.inputs[0].default_value = (1, .95, .9, 1); gloss.inputs["Roughness"].default_value = .14; edge.inputs[0].default_value = .32
    side, near, front = N("ShaderNodeNewGeometry"), N("ShaderNodeMath"), N("ShaderNodeMath"); near.operation = "MULTIPLY"; front.operation = "SUBTRACT"; front.inputs[0].default_value = 1
    L(side.outputs["Backfacing"], front.inputs[1]); L(edge.outputs["Fresnel"], near.inputs[0]); L(front.outputs[0], near.inputs[1]); L(near.outputs[0], mix.inputs[0])
    L(clear.outputs[0], mix.inputs[1]); L(gloss.outputs[0], mix.inputs[2]); L(mix.outputs[0], out.inputs[0]); return m

def pc(M):
    body, edge, cap, dark = material("night", NIGHT, .34, 1), material("rim", GOLD, .25, 1), material("cap", (.050, .038, .033), .45, 0), material("under", (.010, .0085, .008), .5, 0)
    d = empty((0, .25, 2.5), (math.radians(88), 0, 0)); display(d, WIDE, HIGH, .10, .17, body, M[1], M[2] if part == "turn" else quiet((1.75, .2, 1.45)), .07)
    slab("line", WIDE + .012, HIGH + .012, .016, .176, edge, .004, d, (0, 0, .03))
    slab("neck", 1.0, 1.75, .07, .05, body, .02, None, (0, .58, .86), (math.radians(81), 0, 0)); disc("foot", 1.9, .06, body, (0, .32, 0), edge=.02)
    k = empty((-.05, -2.0, .02), (math.radians(3), 0, 0)); slab("board", 4.1, 1.36, .09, .16, body, .03, k); slab("well", 3.94, 1.2, .004, .09, dark, 0, k, (0, 0, .0895))
    def row(y, widths):
        x = -1.93
        for w in widths: slab("key", w - .04, .205, .03, .035, cap, .01, k, (x + w / 2, y, .092)); x += w
    for r, n in enumerate((14, 14, 13, 12)): row(.48 - r * .24, [3.86 / n] * n)
    row(-.48, (.27, .27, .27, .34, 1.45, .34, .3, .3, .32))

def points():
    """Number k of COUNT points that lie evenly on a ball. Only those on land are in place.json."""
    k = LAND + .5; z = 1 - 2 * k / COUNT; a = np.radians((k * 137.50776405) % 360 - 180); c = np.sqrt(1 - z * z); return np.stack([c * np.cos(a), c * np.sin(a), z], -1)

def globe(at):
    h = empty(at); h.rotation_euler = (mathutils.Euler((math.radians(14), 0, 0)).to_matrix() @ mathutils.Matrix.Rotation(math.radians(-90 - 37), 3, "Z")).to_euler()
    bpy.ops.mesh.primitive_uv_sphere_add(radius=R, segments=256, ring_count=128); ball = bpy.context.object; ball.name = "ball"; ball.parent = h; ball.data.materials.append(smoked()); bpy.ops.object.shade_smooth()
    C = points(); E = np.stack([-C[:, 1], C[:, 0], 0 * C[:, 0]], -1); E /= np.linalg.norm(E, axis=1, keepdims=True); U = np.cross(C, E); t = np.arange(12) / 12 * math.tau
    ring_ = np.cos(t)[None, :, None] * E[:, None] + np.sin(t)[None, :, None] * U[:, None]      # little domes: a rim, a shoulder, a top
    co = np.concatenate([C[:, None] * R + DOT * ring_, C[:, None] * (R + DOT * .6) + DOT * .7 * ring_, C[:, None] * (R + DOT * .85)], 1).reshape(-1, 3)
    dome = [(i, (i + 1) % 12, 12 + (i + 1) % 12, 12 + i) for i in range(12)] + [(12 + i, 12 + (i + 1) % 12, 24) for i in range(12)]
    me = bpy.data.meshes.new("dots"); me.from_pydata(co.tolist(), [], [tuple(v + 25 * q for v in f) for q in range(len(C)) for f in dome]); dots = bpy.data.objects.new("dots", me); bpy.context.collection.objects.link(dots); dots.parent = h
    copper = material("dot", GOLD, .3, 1); b = copper.node_tree.nodes["Principled BSDF"]; b.inputs["Emission Color"].default_value = (1, .50, .235, 1); b.inputs["Emission Strength"].default_value = 1.15; me.materials.append(copper)
    for p in me.polygons: p.use_smooth = True
    bpy.ops.mesh.primitive_uv_sphere_add(radius=.042, segments=48, ring_count=24); light = bpy.context.object; light.name = "point"; light.parent = h; light.location = V(POINT) * R * 1.01; light.data.materials.append(glowing("point", (1, .7, .42), 14)); bpy.ops.object.shade_smooth()
    l = bpy.data.lights.new("point", "POINT"); l.energy = 7.56; l.color = (1, .58, .3); l.shadow_soft_size = .042; shine = bpy.data.objects.new("shine", l); bpy.context.collection.objects.link(shine); shine.parent = h; shine.location = V(POINT) * (R * 1.01 + .16)
    return ball, dots, light, shine

def screen():
    bpy.context.view_layer.update(); m = bpy.data.objects["screen"].matrix_world; return m, m.translation.copy(), (m.to_3x3() @ V((0, 0, 1))).normalized()

def other(M, shape):
    pc(M)
    if part in ("bare", "turn"): return 1.95
    m, o, n = screen(); home = V(HOME); far = (home - o).dot(n); inside = part.endswith("2")
    at = V(GOAL) - n * (V(GOAL) - o).dot(n) + n * far if inside else home
    if not inside:                                   # its light on the keys
        l = bpy.data.lights.new("warm", "AREA"); l.shape = "DISK"; l.size = 1; l.energy = 9; l.color = (1, .42, .16); w = bpy.data.objects.new("warm", l); bpy.context.collection.objects.link(w); w.location = at - V((0, 0, R + .01)); w.visible_camera = False
    ball, dots, light, shine = kids = globe(at)
    if part == "pc":
        for k in kids: k.visible_camera = k.visible_glossy = False
    elif part != "whole":
        for k in (dots, light, shine): k.hide_render = True
        if not part.startswith("both"):
            for k in bpy.data.objects:
                if k.type == "MESH" and k not in kids: k.visible_camera = False
        if part == "light": ball.data.materials[0] = dots.data.materials[0]; ball.scale = (1.008,) * 3
    bpy.context.view_layer.update(); return 1.95

def ready(s):
    s.cycles.film_transparent_glass = True; s.cycles.max_bounces = 10; s.camera.data.shift_x = .016
    c = bpy.data.collections.new("screen only"); s.collection.children.link(c); c.objects.link(bpy.data.objects["screen"])     # the large lamp would lie as a grey patch on the dark screen
    for l in [l for l in bpy.data.objects if l.type == "LIGHT" and l.name.startswith("softbox")]: l.light_linking.receiver_collection = c; c.collection_objects[0].light_linking.link_state = "EXCLUDE"

def numbers():
    """What an app needs to put each point at its place in the picture."""
    s = bpy.context.scene; c = s.camera; w, h = s.render.resolution_x, s.render.resolution_y; m, o, n = screen()
    P = c.calc_matrix_camera(bpy.context.evaluated_depsgraph_get(), x=w, y=h) @ c.matrix_world.inverted(); goal = V(GOAL) - n * (V(GOAL) - o).dot(n)
    def to(p): q = P @ V((*p, 1)); return [round((q.x / q.w + 1) / 2, 5), round((1 - q.y / q.w) / 2, 5)]
    r5 = lambda v: [round(x, 5) for x in v]
    return {"camera": [round(v, 6) for row in P for v in row], "eye": r5(c.location), "home": r5(HOME), "radius": R, "on": r5(o), "normal": r5(n), "goal": r5(goal), "touch": to(goal),
            "screen": [to(m @ V((a * (WIDE / 2 - .07), b * (HIGH / 2 - .07), 0))) for a, b in ((-1, 1), (1, 1), (1, -1), (-1, -1))]}

CAM["other"] = (-17, 9, 13.2); SHAPES["other"] = {"pc": 1.06}; SHIFT["other"] = -.05; os.environ["FRAMES"] = "24"
for part in mine[1:] or PARTS:
    if part == "turn": WIDTH, SAMPLES = 1100, 64
    scene("other-pc", "bronze", part == "turn")
    if part != "turn": os.replace(os.path.join(OUT, "other-pc-bronze.png"), os.path.join(OUT, part + ".png"))
    if part == "whole": json.dump(numbers(), open(os.path.join(OUT, "numbers.json"), "w"))
