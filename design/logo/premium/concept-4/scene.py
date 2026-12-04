"""Concept 4: the hallmark.

An original jeweller's mark, like the stamp on an engraved watch caseback: a
disc of black DLC steel with circular graining, its rounded edge polished to
muted champagne, and an H struck in relief in the same champagne. It floats
above the black tile, tipped toward the camera.

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/concept-4/scene.py
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.dont_write_bytecode = True  # leave no __pycache__ beside kit or iconkit
import kit  # noqa: E402

TILT = (math.radians(20.0), math.radians(-16.0), 0.0)
R, THICK, EDGE = 0.54, 0.11, 0.032
Z = 0.12
CHAMPAGNE = "#C9B896"
RING = os.environ.get("SEAL_RING", "0") == "1"


def lights():
    kit.world_studio(strength=1.6)
    kit.area_light("Key", (-2.0, 2.6, 5.5), 1000, (3.0, 3.0))
    kit.emission_panel("Top", (0.0, 1.5, 7.5), (9.0, 6.0), 2.4, gradient=("y", 0.0, 1.0))


def seal():
    dlc = kit.brushed("BlackDLC", "#242427", metallic=1.0, roughness=0.26, aniso=0.85,
                      direction="radial", grain=0.03)
    gold = kit.brushed("Champagne", CHAMPAGNE, metallic=1.0, roughness=0.14, aniso=0.2,
                       direction="radial", grain=0.0)
    disc = kit.rounded_slab("Seal", kit.circle(R, 512), THICK / 2, THICK, EDGE, segs=14,
                            material=dlc, side_material=gold, bottom_radius=0.012,
                            side_from=2)
    h = kit.prism("H", kit.h_outline(0.35, 0.41, 0.096, 0.072), THICK / 2 - 0.002,
                  THICK / 2 + 0.035)
    h.data.materials.append(gold)
    kit.bevel(h, 0.011, segments=3, smooth=True)
    h.parent = disc
    parts = [h]
    if RING:
        ring_pts = kit.circle(R - 0.085, 256)
        ring = kit.prism("Ring", ring_pts, THICK / 2 - 0.002, THICK / 2 + 0.012)
        # cut the middle out with a second prism
        hole = kit.prism("RingHole", kit.circle(R - 0.085 - 0.016, 256), THICK / 2 - 0.01,
                         THICK / 2 + 0.05)
        kit.boolean(ring, hole)
        ring.data.materials.append(gold)
        kit.bevel(ring, 0.004, segments=2, smooth=True)
        ring.parent = disc
        parts.append(ring)
    return disc, parts


def build(mode):
    lights()
    disc, parts = seal()
    disc.location = (0.0, 0.0, Z + THICK / 2)
    disc.rotation_euler = TILT
    sheen = kit.reflect_panel("SealSheen", TILT, 5.0, size=(5.0, 5.0), at=(0, 0, Z),
                              gradient=("y", 0.0, 1.0))
    kit.light_only(sheen, [disc] + parts)
    if mode == "icon":
        top = kit.principled("TileTop", "#0c0c0d", metallic=1.0, roughness=0.42)
        rim = kit.principled("TileRim", "#2a2a2c", metallic=1.0, roughness=0.12)
        kit.tile(top, rim_material=rim, radius=0.05)
    return [disc] + parts


if __name__ == "__main__":
    kit.run(build, HERE, samples=128, clearance=0.06)
