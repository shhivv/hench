"""Hench concept 2: "The sidekick".

A small, round, loyal helper: a soft tangerine gumdrop with big eyes, a
little smile and a bow tie, one hand up as if to say "on it". Run:

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/concept-2/scene.py [-- --preview]
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "common"))

import iconkit as K  # noqa: E402

PALETTE = {
    "bg_top": "#4A3A8E",
    "bg_bottom": "#2B2060",
    "body": "#FF7A3D",
    "ink": "#2A1E4F",
    "bow": "#FFF1DE",
}

Z = 0.50
Z_SQUASH = 0.80
# Body: a tapered column of clay, wider at the base (bottom, top, radii).
BODY = {"bottom": (0.0, -0.17), "top": (0.0, 0.10), "r_bottom": 0.45, "r_top": 0.39}
ARM_UP = {"points": [(0.31, -0.05), (0.44, 0.07), (0.525, 0.225)], "r": 0.068, "tip_r": 0.088}
ARM_DOWN = {"points": [(-0.30, -0.13), (-0.445, -0.25)], "r": 0.064, "tip_r": 0.078}
EYES = {"x": 0.155, "y": 0.11, "half": (0.084, 0.118, 0.05), "glint": 0.024}
SMILE = {"y": -0.06, "half_width": 0.09, "depth": 0.048, "r": 0.028}
BOW = {"y": -0.275, "wing": 0.13, "spread": 0.055, "r": 0.03, "knot_r": 0.042}


def build(mode):
    K.reset_scene()
    K.studio_lighting(world=0.55, key=0.45, key_angle=30.0)
    if mode == "icon":
        bd = K.backdrop(PALETTE["bg_top"], PALETTE["bg_bottom"])
    else:
        bd = K.backdrop("#EEEEEE", "#E4E4E4")

    body_m = K.clay("Body", PALETTE["body"], roughness=0.45, coat=0.4, coat_roughness=0.2)
    ink_m = K.clay("Ink", PALETTE["ink"], roughness=0.3, coat=1.0, coat_roughness=0.04)
    bow_m = K.clay("Bow", PALETTE["bow"], roughness=0.5, coat=0.3, coat_roughness=0.25)
    glint_m = K.clay("Glint", "#FFFFFF", roughness=0.3)

    body = K.metaball("Body", body_m)
    (bx, by0), (_, by1) = BODY["bottom"], BODY["top"]
    K.stroke(body, [(bx, by0, 0), (bx, by1, 0)], BODY["r_bottom"], taper_end=BODY["r_top"])
    for arm in (ARM_UP, ARM_DOWN):
        K.stroke(body, [(x, y, 0.08) for x, y in arm["points"]], arm["r"],
                 taper_end=arm["tip_r"])
    body.location.z = Z
    body.scale.z = Z_SQUASH
    bpy_update()

    surf = K.Surface(body)
    parts = [body]

    for sx in (-1, 1):
        p, n = surf.at(sx * EYES["x"], EYES["y"], lift=-0.015)
        eye = K.uv_blob("Eye", ink_m, p, EYES["half"], segments=64, rings=32)
        eye.rotation_euler = K.upright_rotation(n)
        parts.append(eye)
        gx = sx * EYES["x"] - 0.026
        gy = EYES["y"] + 0.045
        gp, gn = surf.at(gx, gy, lift=0.03)
        g = K.uv_blob("Glint", glint_m, gp, (EYES["glint"],) * 2 + (0.012,))
        g.rotation_euler = K.upright_rotation(gn)

    smile = K.metaball("Smile", ink_m)
    pts = []
    for i in range(41):
        t = -1 + 2 * i / 40
        x = t * SMILE["half_width"]
        y = SMILE["y"] - SMILE["depth"] * (1 - t * t)
        pts.append(tuple(surf.at(x, y, lift=-0.006)[0]))
    K.stroke(smile, pts, SMILE["r"])

    bow = K.metaball("Bow", bow_m)
    y, w, h, r = BOW["y"], BOW["wing"], BOW["spread"], BOW["r"]

    def on(x, yy, lift=0.012):
        return tuple(surf.at(x, yy, lift=lift)[0])

    for sx in (-1, 1):
        # Each wing is a filled triangle: knot -> two outer corners, closed
        # by an outer edge, with strokes fanned across the inside.
        ox = sx * w
        for k in range(7):
            t = k / 6
            yy = y - h + 2 * h * t
            K.stroke(bow, [on(sx * 0.02, y), on(ox, yy)], r)
        K.stroke(bow, [on(ox, y - h), on(ox, y + h)], r)
    K.ball(bow, on(0, y, lift=0.03), BOW["knot_r"] / 0.5)

    # Parent the details to the body so recentring moves everything together.
    for ob in [o for o in parts[1:]] + [smile, bow] + \
            [o for o in K.bpy.data.objects if o.name.startswith("Glint")]:
        ob.parent = body
        ob.matrix_parent_inverse = body.matrix_world.inverted()
    return [body, smile, bow] + parts[1:], bd


def bpy_update():
    K.bpy.context.view_layer.update()


if __name__ == "__main__":
    K.render_all(build, HERE, fit=0.74)
