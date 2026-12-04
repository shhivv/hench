"""The gate in other styles: same shape, different material, light and build.

    GATE_STYLE=chrome /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/concept-3/styles.py -- --only ios,mac --out <folder>

Styles: chrome, champagne, ivory, bone (black gate on a light tile), backlit (light from under the gate) and
inlaid (cut into the tile, the cut in champagne).
"""

import os
import sys

import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import kit  # noqa: E402
import scene as gate_scene  # noqa: E402

STYLE = os.environ.get("GATE_STYLE", "chrome")
SIZE = float(os.environ.get("GATE_SIZE", "0.80"))
BLEED = 1.25
TILT = gate_scene.TILT
Z = gate_scene.Z


def black_tile():
    top = kit.principled("TileTop", "#0c0c0d", metallic=1.0, roughness=0.42)
    rim = kit.principled("TileRim", "#2a2a2c", metallic=1.0, roughness=0.12)
    return kit.tile(top, rim_material=rim, radius=0.05, bleed=BLEED)


def floating_gate(material, sheen=1.6):
    gate = kit.rounded_slab("Gate", gate_scene.gate_outline(), 0.0, 0.16, 0.04, segs=14,
                            material=material, bottom_radius=0.02)
    gate.location = (0.0, 0.0, Z + 0.17)
    gate.rotation_euler = TILT
    gate.scale = (SIZE, SIZE, SIZE)
    if sheen:
        panel = kit.reflect_panel("GateSheen", TILT, sheen, size=(5.0, 5.0), at=(0, 0, Z + 0.17),
                                  gradient=("y", 0.0, 1.0))
        kit.light_only(panel, [gate])
    return gate


def glow_disc(radius, strength, color):
    """A pool of light on the tile, brightest in the middle, that the camera sees."""
    disc = kit.prism("Glow", kit.circle(radius, 256), 0.001, 0.002)
    m = bpy.data.materials.new("GlowMat")
    nt = m.node_tree
    nt.nodes.clear()
    tc = nt.nodes.new("ShaderNodeTexCoord")
    length = nt.nodes.new("ShaderNodeVectorMath")
    length.operation = "LENGTH"
    ramp = nt.nodes.new("ShaderNodeMapRange")
    ramp.interpolation_type = "SMOOTHERSTEP"
    ramp.inputs["From Min"].default_value = 0.0
    ramp.inputs["From Max"].default_value = radius
    ramp.inputs["To Min"].default_value = strength
    ramp.inputs["To Max"].default_value = 0.0
    em = nt.nodes.new("ShaderNodeEmission")
    em.inputs["Color"].default_value = kit.hex_lin(color)
    # See-through, so the light adds onto the tile instead of hiding it.
    clear = nt.nodes.new("ShaderNodeBsdfTransparent")
    add = nt.nodes.new("ShaderNodeAddShader")
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    nt.links.new(tc.outputs["Object"], length.inputs[0])
    nt.links.new(length.outputs["Value"], ramp.inputs["Value"])
    nt.links.new(ramp.outputs["Result"], em.inputs["Strength"])
    nt.links.new(clear.outputs[0], add.inputs[0])
    nt.links.new(em.outputs[0], add.inputs[1])
    nt.links.new(add.outputs[0], out.inputs["Surface"])
    disc.visible_shadow = False
    disc.data.materials.append(m)
    return disc


def build(mode):
    gate_scene.lights()
    ceramic = kit.principled("BlackCeramic", "#060607", metallic=0.0, roughness=0.30,
                             coat=0.5, coat_roughness=0.10, spec=0.5)
    if STYLE == "chrome":
        marks = [floating_gate(kit.principled("Chrome", "#dcdce0", metallic=1.0, roughness=0.07), sheen=2.4)]
    elif STYLE == "champagne":
        gold = kit.brushed("Champagne", "#cbb58c", roughness=0.26, aniso=0.5, direction="x")
        marks = [floating_gate(gold, sheen=2.0)]
    elif STYLE == "ivory":
        ivory = kit.principled("Ivory", "#ebe7de", metallic=0.0, roughness=0.32, coat=0.6, coat_roughness=0.08)
        marks = [floating_gate(ivory, sheen=0.8)]
    elif STYLE == "bone":
        marks = [floating_gate(ceramic)]
        if mode == "icon":
            top = kit.principled("BoneTop", "#e6e2da", metallic=0.0, roughness=0.55)
            rim = kit.principled("BoneRim", "#d2cdc3", metallic=0.0, roughness=0.3)
            kit.tile(top, rim_material=rim, radius=0.05, bleed=BLEED)
            kit.area_light("Fill", (0.0, 0.0, 6.0), 1400, (6.0, 6.0))
        return marks
    elif STYLE == "backlit":
        marks = [floating_gate(ceramic, sheen=1.0)]
        if mode == "icon":
            glow_disc(0.62, 1.4, "#ffcf94")
    elif STYLE == "inlaid":
        if mode != "icon":
            return [floating_gate(ceramic)]
        tile = black_tile()
        outline = [(x * SIZE, y * SIZE) for x, y in gate_scene.gate_outline()]
        gold = kit.brushed("Inlay", "#cbb58c", roughness=0.24, aniso=0.5, direction="x")
        cutter = kit.prism("Cut", outline, -0.06, 0.5, material=gold)
        kit.boolean(tile, cutter)
        return [tile]
    else:
        raise SystemExit(f"unknown GATE_STYLE {STYLE}")
    if mode == "icon":
        black_tile()
    return marks


if __name__ == "__main__":
    kit.run(build, HERE, samples=128, clearance=None if STYLE == "inlaid" else 0.05)
