"""Concept 3: the gate.

Two heavy pillars joined by a high bridge. It reads as an H, and its tall
lower counter is an arched doorway held open: at your service. The form is
one soft-edged slab of satin black ceramic, like a luxury key fob, drawn by
negative space and by the light rolling over its rounded edges. It floats
just above the black tile, tipped toward the camera.

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/concept-3/scene.py
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.dont_write_bytecode = True  # leave no __pycache__ beside kit or iconkit
import kit  # noqa: E402

TILT = (math.radians(12.0), math.radians(-11.0), 0.0)
Z = 0.10


ARCH = os.environ.get("GATE_ARCH", "1") == "1"   # arched doorway
SCALE = 0.88
# How big the gate sits on the tile, by scaling the whole object (edges too): 1 is the first render.
SIZE = float(os.environ.get("GATE_SIZE", "1.0"))
BLEED = float(os.environ.get("GATE_BLEED", "1.0"))


def gate_outline():
    W, H = 0.45, 0.56         # half width, half height
    g = 0.15                  # half the doorway's width
    door_top, notch_bottom = 0.16, 0.37
    pts = [(-W, -H), (-g, -H), (-g, door_top), (g, door_top), (g, -H), (W, -H),
           (W, H), (g, H), (g, notch_bottom), (-g, notch_bottom), (-g, H), (-W, H)]
    door = g - 0.001 if ARCH else 0.02
    radii = [0.10, 0.05, door, door, 0.05, 0.10,
             0.10, 0.05, 0.02, 0.02, 0.05, 0.10]
    k = SCALE
    return kit.fillet([(x * k, y * k) for x, y in pts], [r * k for r in radii],
                      arc_steps=32, count=1000)


def lights():
    kit.world_studio(strength=1.7)
    kit.area_light("Key", (-2.0, 2.6, 5.5), 900, (3.0, 3.0))
    kit.emission_panel("Top", (0.0, 1.5, 7.5), (9.0, 6.0), 2.0, gradient=("y", 0.0, 1.0))


def build(mode):
    lights()
    ceramic = kit.principled("BlackCeramic", "#060607", metallic=0.0, roughness=0.30,
                             coat=0.5, coat_roughness=0.10, spec=0.5)
    # The edge roll (0.04) must stay below the smallest convex fillet (0.044).
    gate = kit.rounded_slab("Gate", gate_outline(), 0.0, 0.16, 0.04, segs=14,
                            material=ceramic, bottom_radius=0.02)
    gate.location = (0.0, 0.0, Z + 0.17)
    gate.rotation_euler = TILT
    gate.scale = (SIZE, SIZE, SIZE)
    sheen = kit.reflect_panel("GateSheen", TILT, 1.6, size=(5.0, 5.0), at=(0, 0, Z + 0.17),
                              gradient=("y", 0.0, 1.0))
    kit.light_only(sheen, [gate])
    if mode == "icon":
        top = kit.principled("TileTop", "#0c0c0d", metallic=1.0, roughness=0.42)
        rim = kit.principled("TileRim", "#2a2a2c", metallic=1.0, roughness=0.12)
        kit.tile(top, rim_material=rim, radius=0.05, bleed=BLEED)
    return [gate]


if __name__ == "__main__":
    kit.run(build, HERE, samples=128, clearance=0.05)
