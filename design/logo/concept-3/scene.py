"""Hench concept 3: "Smiling H".

A chunky, soft clay H whose crossbar dips into a smile. One letterform,
two colours. Run:

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/concept-3/scene.py          # final renders
        ... --python design/logo/concept-3/scene.py -- --preview
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "common"))

import iconkit as K  # noqa: E402

PALETTE = {
    "bg_top": "#FFF4E6",
    "bg_bottom": "#F8D0A6",
    "letter": "#FF6A2B",
}

STEM_X = 0.36        # stem centre lines
STEM_Y = 0.50        # half-length of the stem centre lines
STEM_R = 0.17        # stem tube radius
BAR_R = 0.115        # crossbar tube radius at the middle
BAR_END_R = 0.083    # ... and where it meets the stems
BAR_END_Y = 0.15     # where the crossbar meets the stems
BAR_DIP = -0.46      # bezier control point: lower = bigger smile
BAR_INSET = 0.04     # how far inside each stem the crossbar ends
Z = 0.30             # height of the letter above the backdrop
Z_SQUASH = 0.72      # flatten the tubes a little: pillow rather than balloon


def build(mode):
    K.reset_scene()
    K.studio_lighting(world=0.55, key=0.45, key_angle=30.0)
    if mode == "icon":
        bd = K.backdrop(PALETTE["bg_top"], PALETTE["bg_bottom"])
    else:  # hidden neutral floor for the cut-out mark
        bd = K.backdrop("#EEEEEE", "#E4E4E4")

    mat = K.clay("Letter", PALETTE["letter"], roughness=0.42, coat=0.5,
                 coat_roughness=0.18)
    h = K.metaball("H", mat)
    for sx in (-STEM_X, STEM_X):
        K.stroke(h, [(sx, -STEM_Y, 0), (sx, STEM_Y, 0)], STEM_R)
    # End the bar just inside the stems so the joins fillet without bulging.
    bx = STEM_X - BAR_INSET
    bar = K.quad_bezier((-bx, BAR_END_Y, 0), (0, BAR_DIP, 0), (bx, BAR_END_Y, 0))
    # A smile: full weight in the middle, tapering toward the corners. It is
    # its own metaball family, so it presses into the stems with a clean seam
    # instead of webbing into them.
    smile = K.metaball("Smile", mat)
    K.stroke(smile, bar, BAR_R, profile=lambda t: BAR_END_R + (BAR_R - BAR_END_R) * math.sin(math.pi * t) ** 0.6)
    for ob in (h, smile):
        ob.location.z = Z
        ob.scale.z = Z_SQUASH
    return [h, smile], bd


if __name__ == "__main__":
    K.render_all(build, HERE, fit=0.66)
