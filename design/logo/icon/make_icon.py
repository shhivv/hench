"""Hench's app icon, built the way Apple's guidelines ask (HIG, App icons, 2026):

- a 1024 px square with no mask: the system rounds the corners, the same on iPhone and Mac;
- a background (solid, with the system's automatic gradient) and one foreground layer, the gate, as flat vector art
  with clean edges and no baked-in shadows, highlights or bevels: Liquid Glass adds those, and moves with the light;
- the mark centred; dark, clear and tinted appearances come from the same layers.

The person chose this, Apple's glass, over a 3D render. HENCH_3D=1 builds the other version kept for reference: the
foreground layer is the gate rendered in Blender (bevelled, glossy black ceramic) on a transparent background, with
the system's glass off for it. Apple accepts a bitmap layer, but its glass then doesn't apply to the gate.

It writes an Icon Composer document per variant (`<variant>/Hench.icon`), then renders each with Icon Composer's
`ictool`, as the system draws it, for iOS and macOS in every appearance.

    python3 design/logo/icon/make_icon.py
"""

import json
import math
import os
import shutil
import subprocess
import tempfile

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ICTOOL = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
BLENDER = "/Applications/Blender.app/Contents/MacOS/Blender"
SCENE = os.path.join(os.path.dirname(HERE), "premium", "symbols", "symbols.py")
FLAT = os.environ.get("HENCH_3D") != "1"
CANVAS = 1024
# The gate's height on the canvas: a little bigger than the 40% the person saw.
HEIGHT = 0.47 * CANVAS

# Proportions, in the units the gate was first drawn in: W and H are half the width and height, g half the openings'
# width, door the top of the arched doorway, notch the bottom of the top notch, round whether the notch is rounded.
VARIANTS = {
    "original": dict(W=0.45, H=0.56, g=0.15, door=0.16, notch=0.37, round=False),
    "even": dict(W=0.45, H=0.56, g=0.14, door=0.02, notch=0.30, round=False),
    "rounded": dict(W=0.45, H=0.56, g=0.14, door=0.04, notch=0.30, round=True),
}
# The colours of the dark appearance, which the person preferred to the first default (charcoal fading to pure black
# looked odd): an even near-black background with a gentle fade, and a graphite gate fading darker toward the bottom.
# Gradients run top to bottom. The dark appearance keeps the same.
GATE = {"default": [(0.420, 0.420, 0.420), (0.180, 0.180, 0.184)],
        "dark": [(0.420, 0.420, 0.420), (0.180, 0.180, 0.184)]}
BACKGROUND = [(0.122, 0.122, 0.125), (0.063, 0.063, 0.066)]
RENDITIONS = ["Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"]


def outline(W, H, g, door, notch, round):
    """The gate's corners (y up, CCW) and the radius at each. No corner is sharp, as the guidelines ask."""
    pts = [(-W, -H), (-g, -H), (-g, door), (g, door), (g, -H), (W, -H),
           (W, H), (g, H), (g, notch), (-g, notch), (-g, H), (-W, H)]
    top = g if round else 0.04
    radii = [0.10, 0.05, g, g, 0.05, 0.10, 0.10, 0.05, top, top, 0.05, 0.10]
    return pts, radii


def svg_path(pts, radii, scale, cx, cy):
    """A path with true arcs for each rounded corner, in SVG coordinates (y down)."""
    n = len(pts)
    to_svg = lambda p: (cx + p[0] * scale, cy - p[1] * scale)  # noqa: E731
    corners = []
    for i in range(n):
        a, b, c = pts[i - 1], pts[i], pts[(i + 1) % n]
        u1 = (a[0] - b[0], a[1] - b[1])
        u2 = (c[0] - b[0], c[1] - b[1])
        l1, l2 = math.hypot(*u1), math.hypot(*u2)
        u1, u2 = (u1[0] / l1, u1[1] / l1), (u2[0] / l2, u2[1] / l2)
        angle = math.acos(max(-1.0, min(1.0, u1[0] * u2[0] + u1[1] * u2[1])))
        r = radii[i]
        t = r / math.tan(angle / 2)
        start = (b[0] + u1[0] * t, b[1] + u1[1] * t)
        end = (b[0] + u2[0] * t, b[1] + u2[1] * t)
        # A left turn in a CCW outline is a convex corner; flipped to y down, its arc runs counterclockwise on
        # screen (sweep 0), and a concave corner's runs clockwise (sweep 1).
        cross = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
        corners.append((start, end, r, 0 if cross > 0 else 1))
    d = []
    for i, (start, end, r, sweep) in enumerate(corners):
        sx, sy = to_svg(start)
        ex, ey = to_svg(end)
        d.append(f"{'M' if i == 0 else 'L'} {sx:.2f} {sy:.2f}")
        d.append(f"A {r * scale:.2f} {r * scale:.2f} 0 0 {sweep} {ex:.2f} {ey:.2f}")
    return " ".join(d) + " Z"


def colour(rgb):
    return "srgb:" + ",".join(f"{v:.5f}" for v in (*rgb, 1.0))


def render_3d(proportions, out):
    """The gate in Blender, straight on, alone on a transparent background, 1024 px."""
    env = dict(os.environ, HENCH_SYMBOL="gate", MARK_RES="1024",
               GATE_W=str(proportions["W"]), GATE_H=str(proportions["H"]), GATE_G=str(proportions["g"]),
               GATE_DOOR=str(proportions["door"]), GATE_NOTCH=str(proportions["notch"]),
               GATE_ROUND="1" if proportions["round"] else "0")
    with tempfile.TemporaryDirectory() as work:
        result = subprocess.run([BLENDER, "--background", "--python", SCENE, "--", "--only", "mark", "--out", work],
                                env=env, capture_output=True, text=True, timeout=900)
        mark = os.path.join(work, "mark-512.png")
        if result.returncode != 0 or not os.path.exists(mark):
            raise SystemExit(f"Blender failed: {result.stderr[-800:]}")
        shutil.copy(mark, out)


def layer_3d(path):
    """The rendered gate as a layer: scaled so the gate is HEIGHT tall, and centred (points run down in y)."""
    image = Image.open(path)
    left, top, right, bottom = image.getchannel("A").point(lambda a: 255 if a > 8 else 0).getbbox()
    scale = HEIGHT / (bottom - top)
    dx = (image.width / 2 - (left + right) / 2) * scale
    dy = (image.height / 2 - (top + bottom) / 2) * scale
    return {"glass": False, "hidden": False, "image-name": "gate-3d.png", "name": "gate",
            "position": {"scale": round(scale, 4), "translation-in-points": [round(dx, 2), round(dy, 2)]}}


def write_icon(folder, proportions):
    pts, radii = outline(**proportions)
    scale = HEIGHT / (2 * proportions["H"])
    icon = os.path.join(folder, "Hench.icon")
    shutil.rmtree(icon, ignore_errors=True)
    os.makedirs(os.path.join(icon, "Assets"))
    with open(os.path.join(icon, "Assets", "gate.svg"), "w") as f:  # the flat art; the 3D layer is drawn from it
        f.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" viewBox="0 0 {CANVAS} {CANVAS}">'
                f'<path fill="#4d4d52" d="{svg_path(pts, radii, scale, CANVAS / 2, CANVAS / 2)}"/></svg>\n')
    if not FLAT:
        render_3d(proportions, os.path.join(icon, "Assets", "gate-3d.png"))
        os.remove(os.path.join(icon, "Assets", "gate.svg"))  # only the layer in use ships
    flat_layer = {
                "fill-specializations": [
                    {"value": {"linear-gradient": [colour(c) for c in GATE["default"]]}},
                    {"appearance": "dark", "value": {"linear-gradient": [colour(c) for c in GATE["dark"]]}},
                ],
                "glass": True,
                "hidden": False,
                "image-name": "gate.svg",
                "name": "gate",
                "position": {"scale": 1.0, "translation-in-points": [0, 0]},
    }
    document = {
        "fill": {"linear-gradient": [colour(c) for c in BACKGROUND]},
        "groups": [{
            "layers": [flat_layer if FLAT else layer_3d(os.path.join(icon, "Assets", "gate-3d.png"))],
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "translucency": {"enabled": False, "value": 0.5},
        }],
        "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
    }
    with open(os.path.join(icon, "icon.json"), "w") as f:
        json.dump(document, f, indent=2)
    return icon


def render(icon, out, platform, rendition, size=1024):
    args = [ICTOOL, icon, "--export-image", "--output-file", out, "--platform", platform, "--rendition", rendition,
            "--width", str(size), "--height", str(size), "--scale", "1"]
    if rendition.startswith("Tinted"):
        args += ["--tint-color", "0.08", "--tint-strength", "0.6"]
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode != 0 or not os.path.exists(out):
        raise SystemExit(f"ictool failed for {out}: {result.stderr.strip() or result.stdout.strip()}")


def main():
    for name, proportions in VARIANTS.items():
        folder = os.path.join(HERE, name)
        icon = write_icon(folder, proportions)
        for platform in ("iOS", "macOS"):
            for rendition in RENDITIONS:
                render(icon, os.path.join(folder, f"{platform}-{rendition}.png"), platform, rendition)
        print(folder)


if __name__ == "__main__":
    main()
