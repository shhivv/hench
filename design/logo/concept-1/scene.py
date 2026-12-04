"""Hench concept 1: "Helping hand".

A chunky soft-clay hand raised in a friendly wave: an extra pair of hands
that's glad to help. Cream hand on a warm tangerine field; the standalone
mark is tangerine so it reads on white pages. Run:

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/concept-1/scene.py [-- --preview]
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "common"))

import iconkit as K  # noqa: E402
from mathutils import Matrix, Vector  # noqa: E402

PALETTE = {
    "bg_top": "#FF9A57",
    "bg_bottom": "#F2582D",
    "hand": "#F8E9D6",        # in the icon
    "hand_mark": "#FF6A2B",   # standalone mark
}

TILT_DEG = -12.0       # lean the hand into a wave (negative = clockwise)
OFFSET = (0.0, 0.0)
Z = 0.32
Z_SQUASH = 0.75

FINGER_R = 0.098
THUMB_R = 0.104
# (base, tip) per finger in the hand's own frame, palm centre near the origin.
FINGERS = [
    ((-0.20, 0.02), (-0.40, 0.40)),    # index
    ((-0.07, 0.07), (-0.13, 0.53)),    # middle
    ((0.07, 0.06), (0.15, 0.50)),      # ring
    ((0.20, 0.00), (0.40, 0.32)),      # little
]
THUMB = [(-0.21, -0.27), (-0.40, -0.15), (-0.55, 0.02)]
PALM = {"centre": (0.0, -0.17), "half": (0.30, 0.30)}


def hand(ob):
    rot = Matrix.Rotation(math.radians(TILT_DEG), 3, "Z")

    def P(x, y):
        v = rot @ Vector((x, y, 0.0))
        return (v.x + OFFSET[0], v.y + OFFSET[1], 0.0)

    # Palm: a few overlapping horizontal strokes make a soft pillow.
    cx, cy = PALM["centre"]
    hx, hy = PALM["half"]
    rows = 7
    for i in range(rows):
        t = i / (rows - 1)
        y = cy - hy + 0.12 + t * (2 * hy - 0.24)
        # round off the heel of the hand
        w = hx - 0.12 - 0.06 * (1 - t) ** 2
        K.stroke(ob, [P(cx - w, y), P(cx + w, y)], 0.125)
    for base, tip in FINGERS:
        K.stroke(ob, [P(*base), P(*tip)], FINGER_R)
    K.stroke(ob, [P(*p) for p in THUMB], THUMB_R)


def build(mode):
    K.reset_scene()
    K.studio_lighting(world=0.55, key=0.45, key_angle=30.0)
    if mode == "icon":
        bd = K.backdrop(PALETTE["bg_top"], PALETTE["bg_bottom"])
        colour = PALETTE["hand"]
    else:
        bd = K.backdrop("#EEEEEE", "#E4E4E4")
        colour = PALETTE["hand_mark"]
    mat = K.clay("Hand", colour, roughness=0.5, coat=0.35, coat_roughness=0.25)
    ob = K.metaball("Hand", mat)
    hand(ob)
    ob.location.z = Z
    ob.scale.z = Z_SQUASH
    return [ob], bd


if __name__ == "__main__":
    K.render_all(build, HERE, fit=0.68)
