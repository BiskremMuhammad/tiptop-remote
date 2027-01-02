"""Renders the pointer of somebody who connects to this computer, and your own small one.
blender -b -t 4 --factory-startup -P render.py -- OUT_DIR
Uses the light and the parts of ../devices/render.py. The shape is ours: no system's own pointer looks like it.
Then: python3 pack.py OUT_DIR
"""
import sys, os, json
HERE = os.path.dirname(os.path.abspath(__file__)); DEVICES = os.path.join(HERE, "../devices/render.py")
out = sys.argv[sys.argv.index("--") + 1]; sys.argv = ["--", out, "640", "128"]
__name__ = "second pointer"; exec(compile(open(DEVICES).read(), DEVICES, "exec"))
import mathutils
GOLD, INK, STEPS = (.62, .33, .17), (.014, .010, .008), 16
AWAY, TOUCH, LID = (-24, 26, 12), (-9, 9, 0), 84      # how it leans outside, and on the screen; how steep a screen stands
step, lit, own, tips = 0, False, False, []

def dart(size, grow=1):
    """A point, two wings and a notch between them, leaning to the left."""
    a = math.radians(33); ahead, aside = Vector((-math.sin(a), math.cos(a))), Vector((math.cos(a), math.sin(a))); middle = ahead * -.92
    return [(middle + ((ahead * -x + aside * y) - middle) * grow) * size for x, y in ((0, 0), (1.56, .66), (1.20, 0), (1.56, -.66))]

def plate(name, points, thick, round_, mat, parent, z=0, edge=.05):
    bm = bmesh.new(); bm.faces.new([bm.verts.new((p.x, p.y, 0)) for p in points]); bmesh.ops.bevel(bm, geom=bm.verts[:], offset=round_, segments=12, profile=.5, affect="VERTICES")
    top = bmesh.ops.extrude_face_region(bm, geom=bm.faces[:])["geom"]; bmesh.ops.translate(bm, vec=(0, 0, thick), verts=[v for v in top if isinstance(v, bmesh.types.BMVert)]); bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new(name); bm.to_mesh(me); bm.free(); o = bpy.data.objects.new(name, me); bpy.context.collection.objects.link(o); me.materials.append(mat); o.parent = parent; o.location.z = z
    for p in me.polygons: p.use_smooth = True
    b = o.modifiers.new("edge", "BEVEL"); b.width = min(edge, thick * .45); b.segments = 6; b.limit_method = "ANGLE"; b.angle_limit = math.radians(50); b.harden_normals = True; return o

def pointer(M, shape):
    k = step / (STEPS - 1); lean = [a + (b - a) * k for a, b in zip(AWAY, TOUCH)]; h = empty()
    h.rotation_euler = (mathutils.Euler((math.radians(LID), 0, 0)).to_matrix() @ mathutils.Euler([math.radians(v) for v in (lean if not own else (0, 0, 0))]).to_matrix()).to_euler()
    if own:
        plate("line", dart(1), .05, .09, material("white", (.9, .86, .8), .4, 0), h); plate("face", dart(1, .74), .02, .05, material("ink", INK, .4, 0), h, .045); return -.55
    copper = material("copper", GOLD, .22, 1); b = copper.node_tree.nodes["Principled BSDF"]; b.inputs["Emission Color"].default_value = (1, .20, .03, 1); b.inputs["Emission Strength"].default_value = .42 if lit else 0
    plate("rim", dart(1), .13, .10, copper, h); plate("face", dart(1, .80), .05, .07, material("ink", INK, .5, 0, .15), h, .10, .02); return -.55

def ready(s):
    bpy.context.view_layer.update(); p = world_to_camera_view(s, s.camera, Vector((0, 0, 0))); tips.append([round(p.x, 5), round(1 - p.y, 5)]); s.camera.data.shift_x = 0

CAM["pointer"] = (-20, 11, 4.7); SHAPES["pointer"] = {"a": 1}
def shot(name): scene("pointer", "bronze"); os.replace(f"{OUT}/pointer-bronze.png", f"{OUT}/{name}.png")
for lit in (False, True):
    for step in range(STEPS): shot(f"{'lit' if lit else 'dark'}-{step:02d}")
own = True; shot("own"); json.dump(tips, open(os.path.join(OUT, "tips.json"), "w"))
