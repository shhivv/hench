"""Concept 1: the black-metal H.

A precise H machined from black anodised aluminium. Its faces are bead-blasted
matte black; every edge is a polished diamond-cut chamfer that catches the
studio's horizon light, so the letter is drawn by thin lines of light. It
hovers just above a bevelled black tile, turned slightly toward the camera.

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/concept-1/scene.py
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.dont_write_bytecode = True  # leave no __pycache__ beside kit or iconkit
import kit  # noqa: E402


TILT = (math.radians(11.0), math.radians(-11.0), 0.0)


def lights():
    kit.world_studio(strength=1.6)
    # Soft key, upper left: a broad sheen on the matte faces and the shadow.
    kit.area_light("Key", (-2.0, 2.6, 5.5), 1100, (3.0, 3.0))
    # Overhead panel, fading toward the bottom of the frame: the gradient
    # the satin tile reflects.
    kit.emission_panel("Top", (0.0, 1.5, 7.5), (9.0, 6.0), 2.6, gradient=("y", 0.0, 1.0))


def materials():
    face = kit.principled("AnodisedSatin", "#232326", metallic=1.0, roughness=0.30)
    cut = kit.brushed("DiamondCut", "#c9c9cb", metallic=1.0, roughness=0.14,
                      aniso=0.4, direction="x", grain=0.0)
    return face, cut


def h_mark(face, cut, z_bottom=0.06):
    h = kit.prism("H", kit.h_outline(0.80, 0.96, 0.235, 0.175), 0.0, 0.16)
    h.data.materials.append(face)
    h.data.materials.append(cut)
    kit.bevel(h, 0.024, segments=4, profile=0.5, smooth=True, material_index=1)
    h.location = (0.0, 0.0, z_bottom)
    h.rotation_euler = TILT
    return h


def build(mode):
    lights()
    face, cut = materials()
    h = h_mark(face, cut)
    # The softbox the H's face mirrors: a gradient, bright toward the top.
    sheen = kit.reflect_panel("FaceSheen", TILT, 7.5, size=(5.0, 5.0), at=(0, 0, 0.15),
                              gradient=("y", 0.0, 1.0))
    kit.light_only(sheen, [h])
    if mode == "icon":
        top = kit.principled("TileTop", "#0c0c0d", metallic=1.0, roughness=0.42)
        rim = kit.principled("TileRim", "#2a2a2c", metallic=1.0, roughness=0.12)
        kit.tile(top, rim_material=rim, radius=0.05)
    return [h]


if __name__ == "__main__":
    kit.run(build, HERE, samples=128, clearance=0.05)
