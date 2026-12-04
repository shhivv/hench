"""Concept 2: the metal card.

A heavy card of brushed black-PVD steel, its rounded edge polished back to
bare steel so it carries a thin line of light. One mark is laser-engraved
through the coating: an H in bright steel, set in the wordmark's wide
proportions. It floats just above the black tile, turned a little and lying
back so its far edge recedes, with a soft contact shadow.

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/concept-2/scene.py
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.dont_write_bytecode = True  # leave no __pycache__ beside kit or iconkit
import kit  # noqa: E402

CARD_W, CARD_H, CARD_R = 1.30, 0.82, 0.07
THICK, EDGE = 0.055, 0.022
ENGRAVE = 0.010


TILT = tuple(math.radians(float(a)) for a in os.environ.get("CARD_TILT", "-16,0,-8").split(","))


def lights():
    kit.world_studio(strength=1.6)
    kit.area_light("Key", (-2.0, 2.6, 5.5), 1100, (3.0, 3.0))
    kit.emission_panel("Top", (0.0, 1.5, 7.5), (9.0, 6.0), 2.6, gradient=("y", 0.0, 1.0))


def card():
    pvd = kit.brushed("BlackPVD", "#18181a", metallic=1.0, roughness=0.30,
                      aniso=0.6, direction="x", grain=0.03)
    steel = kit.brushed("Steel", "#c8c7c4", metallic=1.0, roughness=0.16,
                        aniso=0.3, direction="x", grain=0.0)
    engraved = kit.brushed("SteelEngraved", "#a9a7a2", metallic=1.0, roughness=0.42,
                           aniso=0.3, direction="x", grain=0.04)
    c = kit.rounded_slab("Card", kit.rounded_rect(CARD_W, CARD_H, CARD_R), THICK / 2, THICK,
                         EDGE, segs=12, material=pvd, side_material=steel,
                         bottom_radius=EDGE, side_from=3)
    cutter = kit.prism("Engrave", kit.h_outline(0.42, 0.31, 0.084, 0.068),
                       THICK / 2 - ENGRAVE, THICK / 2 + 0.05, engraved)
    kit.boolean(c, cutter)
    return c


def build(mode):
    lights()
    c = card()
    c.location = (0.0, 0.0, 0.26)
    c.rotation_euler = TILT
    # The softbox the card face mirrors: a gradient, bright at the top.
    sheen = kit.reflect_panel("CardSheen", TILT, 0.9, size=(6.0, 5.0), at=(0, 0, 0.26),
                              gradient=("y", 0.0, 1.0))
    kit.light_only(sheen, [c])
    if mode == "icon":
        top = kit.principled("TileTop", "#0c0c0d", metallic=1.0, roughness=0.42)
        rim = kit.principled("TileRim", "#2a2a2c", metallic=1.0, roughness=0.12)
        kit.tile(top, rim_material=rim, radius=0.05)
    return [c]


if __name__ == "__main__":
    kit.run(build, HERE, samples=128, clearance=0.08)
