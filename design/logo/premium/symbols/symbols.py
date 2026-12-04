"""Symbols in place of the H, in the gate's black ceramic, floating above the black tile.

    HENCH_SYMBOL=bell /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/symbols/symbols.py -- --only ios,mac --out <folder>

Symbols: gate (the H, for comparison), bell (a concierge bell: at your service), bowtie (black tie, the butler), arch (a door held open),
pair (two pebbles: you and your helper), bubble (a message: you text it), ring (quiet luxury, always with you).
"""

import math
import os
import sys

import bmesh
import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
PREMIUM = os.path.dirname(HERE)
sys.path.insert(0, PREMIUM)
sys.path.insert(0, os.path.join(PREMIUM, "concept-3"))
sys.dont_write_bytecode = True
import kit  # noqa: E402
import scene as gate_scene  # noqa: E402

SYMBOL = os.environ.get("HENCH_SYMBOL", "bell")
# The longest side of the symbol, as the camera sees it, in tile units (the tile spans 2).
EXTENT = float(os.environ.get("HENCH_EXTENT", "0.80"))
# Straight on: the face looks at the camera, with no tilt.
FACE = (0.0, 0.0, 0.0)
Z = gate_scene.Z


def ceramic():
    return kit.principled("BlackCeramic", "#060607", metallic=0.0, roughness=0.30,
                          coat=0.5, coat_roughness=0.10, spec=0.5)


def mesh_object(name, bm, material, smooth=True):
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    if smooth:
        me.polygons.foreach_set("use_smooth", [True] * len(me.polygons))
    me.materials.append(material)
    ob = bpy.data.objects.new(name, me)
    kit.link(ob)
    return ob


def sphere(name, r, material, at=(0, 0, 0), hemisphere=False, squash=1.0):
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=128, v_segments=64, radius=r)
    if hemisphere:
        bmesh.ops.delete(bm, geom=[v for v in bm.verts if v.co.z < -1e-5], context="VERTS")
    for v in bm.verts:
        v.co.z *= squash
    ob = mesh_object(name, bm, material)
    ob.location = at
    return ob


def cylinder(name, r, depth, material, at=(0, 0, 0)):
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, segments=64, radius1=r, radius2=r, depth=depth)
    ob = mesh_object(name, bm, material)
    ob.location = at
    return ob


def join(objects, name):
    bpy.ops.object.select_all(action="DESELECT")
    for ob in objects:
        ob.select_set(True)
    bpy.context.view_layer.objects.active = objects[0]
    bpy.ops.object.join()
    ob = bpy.context.view_layer.objects.active
    ob.name = name
    return ob


def slab(name, outline, material, depth=0.16, radius=0.035):
    return kit.rounded_slab(name, outline, 0.0, depth, radius, segs=14, material=material, bottom_radius=0.02)


def bell(m):
    base = slab("Base", kit.circle(0.44, 512), m, depth=0.10, radius=0.04)
    dome = sphere("Dome", 0.34, m, hemisphere=True, squash=0.95)
    top = 0.34 * 0.95
    stem = cylinder("Stem", 0.04, 0.14, m, at=(0, 0, top + 0.06))
    knob = sphere("Knob", 0.085, m, at=(0, 0, top + 0.15), squash=0.8)
    ob = join([base, dome, stem, knob], "Bell")
    ob.rotation_euler = (math.radians(-72), 0.0, 0.0)  # seen from the front, a little from above
    return ob


def bowtie(m):
    wing = [(-0.52, -0.30), (-0.10, -0.11), (0.10, -0.11), (0.52, -0.30), (0.52, 0.30), (0.10, 0.11),
            (-0.10, 0.11), (-0.52, 0.30)]
    radii = [0.09, 0.07, 0.07, 0.09, 0.09, 0.07, 0.07, 0.09]
    tie = slab("Wings", kit.fillet(wing, radii, arc_steps=32, count=1000), m, depth=0.13)
    knot = slab("Knot", kit.rounded_rect(0.24, 0.30, 0.07), m, depth=0.13)
    knot.location.z = 0.035
    ob = join([tie, knot], "Bowtie")
    ob.rotation_euler = FACE
    return ob


def arch(m):
    W, top, bottom, g, door_top = 0.36, 0.48, -0.48, 0.15, 0.10
    pts = [(-W, bottom), (-g, bottom), (-g, door_top), (g, door_top), (g, bottom), (W, bottom), (W, top), (-W, top)]
    radii = [0.06, 0.05, g - 0.001, g - 0.001, 0.05, 0.06, W - 0.001, W - 0.001]
    ob = slab("Arch", kit.fillet(pts, radii, arc_steps=48, count=1200), m)
    ob.rotation_euler = FACE
    return ob


def pair(m):
    big = sphere("You", 0.34, m, at=(-0.13, -0.08, 0.0))
    small = sphere("Hench", 0.15, m, at=(0.33, 0.25, 0.0))
    return join([big, small], "Pair")


def bubble(m):
    pts = [(-0.24, -0.30), (0.46, -0.30), (0.46, 0.32), (-0.46, 0.32), (-0.46, -0.16), (-0.52, -0.44)]
    radii = [0.06, 0.24, 0.24, 0.24, 0.10, 0.05]
    ob = slab("Bubble", kit.fillet(pts, radii, arc_steps=40, count=1000), m)
    ob.rotation_euler = FACE
    return ob


def ring(m):
    bpy.ops.mesh.primitive_torus_add(major_radius=0.34, minor_radius=0.085, major_segments=160, minor_segments=48)
    ob = bpy.context.active_object
    ob.name = "Ring"
    ob.data.polygons.foreach_set("use_smooth", [True] * len(ob.data.polygons))
    ob.data.materials.append(m)
    ob.rotation_euler = FACE
    return ob


def env(name, default):
    return float(os.environ.get(name, default))


def gate_outline():
    """The gate, its proportions set per render: GATE_W and GATE_H (half width and height), GATE_G (half the
    openings' width), GATE_DOOR (top of the arched doorway), GATE_NOTCH (bottom of the top notch) and
    GATE_ROUND (1: the notch rounded like the doorway)."""
    W, H, g = env("GATE_W", 0.45), env("GATE_H", 0.56), env("GATE_G", 0.15)
    door_top, notch_bottom = env("GATE_DOOR", 0.16), env("GATE_NOTCH", 0.37)
    notch = g - 0.001 if env("GATE_ROUND", 0) else 0.04
    pts = [(-W, -H), (-g, -H), (-g, door_top), (g, door_top), (g, -H), (W, -H),
           (W, H), (g, H), (g, notch_bottom), (-g, notch_bottom), (-g, H), (-W, H)]
    radii = [0.10, 0.05, g - 0.001, g - 0.001, 0.05, 0.10, 0.10, 0.05, notch, notch, 0.05, 0.10]
    k = 0.88
    return kit.fillet([(x * k, y * k) for x, y in pts], [r * k for r in radii], arc_steps=32, count=1000)


def gate(m):
    ob = kit.rounded_slab("Gate", gate_outline(), 0.0, 0.16, 0.04, segs=14, material=m, bottom_radius=0.02)
    ob.rotation_euler = FACE
    return ob


BUILDERS = {"gate": gate, "bell": bell, "bowtie": bowtie, "arch": arch, "pair": pair, "bubble": bubble, "ring": ring}


def fit(ob):
    """Scale so the longest side the camera sees is EXTENT."""
    bpy.context.view_layer.update()
    P = kit.world_points([ob])
    extent = max(P[:, 0].max() - P[:, 0].min(), P[:, 1].max() - P[:, 1].min())
    ob.scale = [s * EXTENT / extent for s in ob.scale]


def build(mode):
    gate_scene.lights()
    m = ceramic()
    ob = BUILDERS[SYMBOL](m)
    ob.location.z += Z + 0.17
    fit(ob)
    sheen = kit.reflect_panel("Sheen", FACE, env("SHEEN", 1.6), size=(5.0, 5.0), at=(0, 0, Z + 0.17), gradient=("y", 0.0, 1.0))
    kit.light_only(sheen, [ob])
    if mode == "icon":
        top = kit.principled("TileTop", "#0c0c0d", metallic=1.0, roughness=0.42)
        rim = kit.principled("TileRim", "#2a2a2c", metallic=1.0, roughness=0.12)
        kit.tile(top, rim_material=rim, radius=0.05, bleed=1.25)
    return [ob]


if __name__ == "__main__":
    kit.run(build, HERE, samples=128, clearance=0.05)
