"""Scene kit for the premium Hench icons (Blender 5, Cycles).

Every concept renders one square artwork: a bevelled black tile that fills the
frame, with the object on it, seen through a long-lens perspective camera.

    ios-1024.png  that render, opaque and full-bleed (iOS rounds the corners)
    mac-1024.png  the same pixels, scaled to 824 px, masked to the macOS
                  rounded square with a 100 px margin and a soft drop shadow
    mark-512.png  the object alone on a transparent background

Run headless from anywhere:

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/premium/concept-N/scene.py [-- --preview]
        [-- --only ios,mark] [-- --samples 64] [-- --out /tmp/x]

Reuses the read-only helpers in design/logo/common/iconkit.py.
"""

import math
import os
import sys

import bpy
import numpy as np
from mathutils import Vector

PREMIUM = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(PREMIUM, "..", "common"))
import iconkit as ik  # noqa: E402  (shared, read-only)

hex_lin = ik.hex_lin
link = ik.link

FRAME = 2.0           # the tile's top face spans [-1, 1] at z = 0
SENSOR = 36.0
LENS = 85.0           # a product-shot lens: gentle perspective
SQUIRCLE_N = 5.0      # same superellipse as iconkit's macOS mask

BLACK = "#0B0B0C"
OFFWHITE = "#EDEBE6"


# ---------------------------------------------------------------------------
# Scene, camera, colour

def new_scene():
    return ik.reset_scene()


def cam_distance(frame=FRAME, lens=LENS):
    return frame * lens / SENSOR


def camera(scene, frame=FRAME, center=(0.0, 0.0), z_plane=0.0, lens=LENS):
    """Perspective camera looking straight down -Z, +Y up.

    A plane at z = z_plane spans exactly `frame` units across the image, so a
    tile lying in that plane stays a true square while raised or tilted
    objects show their sides.
    """
    data = bpy.data.cameras.new("Camera")
    data.type = "PERSP"
    data.lens = lens
    data.sensor_fit = "HORIZONTAL"
    data.sensor_width = SENSOR
    data.clip_start = 0.05
    data.clip_end = 200.0
    cam = bpy.data.objects.new("Camera", data)
    cam.location = (center[0], center[1], z_plane + cam_distance(frame, lens))
    cam.rotation_euler = (0.0, 0.0, 0.0)
    link(cam, scene)
    scene.camera = cam
    return cam


def colour_management(scene, exposure=0.0, look="Medium High Contrast"):
    vs = scene.view_settings
    try:
        vs.view_transform = "AgX"
    except TypeError:
        vs.view_transform = "Filmic"
    for name in (look, "AgX - " + look, "None"):
        try:
            vs.look = name
            break
        except TypeError:
            continue
    vs.exposure = exposure
    vs.gamma = 1.0


# ---------------------------------------------------------------------------
# Outlines (numpy, CCW, closed implicitly)

def resample_closed(pts, count):
    pts = np.asarray(pts, dtype=np.float64)
    closed = np.vstack([pts, pts[:1]])
    seg = np.hypot(*np.diff(closed, axis=0).T)
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    t = np.linspace(0.0, cum[-1], count, endpoint=False)
    return np.c_[np.interp(t, cum, closed[:, 0]), np.interp(t, cum, closed[:, 1])]


def superellipse(a, b, n=SQUIRCLE_N, count=720):
    t = np.linspace(0.0, 2 * np.pi, 20000, endpoint=False)
    c, s = np.cos(t), np.sin(t)
    x = a * np.sign(c) * np.abs(c) ** (2.0 / n)
    y = b * np.sign(s) * np.abs(s) ** (2.0 / n)
    return resample_closed(np.c_[x, y], count)


def rounded_rect(w, h, r, count=480):
    pts = []
    corners = [(w / 2 - r, -h / 2 + r, -90), (w / 2 - r, h / 2 - r, 0),
               (-w / 2 + r, h / 2 - r, 90), (-w / 2 + r, -h / 2 + r, 180)]
    for cx, cy, a0 in corners:
        for i in range(64):
            a = math.radians(a0 + 90.0 * i / 63)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    return resample_closed(pts, count)


def circle(r, count=360):
    t = np.linspace(0.0, 2 * np.pi, count, endpoint=False)
    return np.c_[r * np.cos(t), r * np.sin(t)]


def outward_normals(pts):
    tan = np.roll(pts, -1, axis=0) - np.roll(pts, 1, axis=0)
    tan /= np.linalg.norm(tan, axis=1)[:, None]
    return np.c_[tan[:, 1], -tan[:, 0]]


# ---------------------------------------------------------------------------
# Geometry

def rounded_slab(name, outline, z_top, depth, radius, segs=10, material=None,
                 profile="round", side_material=None, bottom_radius=0.0, side_from=1):
    """A slab from a CCW outline with a rounded (or chamfered) top edge.

    The outline is the slab's widest silhouette; the top face is inset by
    `radius`. With bottom_radius the underside is rounded too (a pebble).
    Concave outlines work if their fillets are wider than the radii.
    Faces from edge ring `side_from` down get `side_material`.
    """
    P = np.asarray(outline, dtype=np.float64)
    N = outward_normals(P)
    n = len(P)

    def roll(r, z0, down):
        out = []
        for i in range(segs + 1):
            f = i / segs
            if profile == "round":
                phi = 0.5 * math.pi * f
                inset, dz = r * (1 - math.sin(phi)), r * (1 - math.cos(phi))
            else:
                inset, dz = r * (1 - f), r * f
            out.append((inset, z0 - dz) if down else (inset, z0 + dz))
        return out

    rings = roll(radius, z_top, True)
    z_bot = z_top - depth
    if bottom_radius > 0:
        rings += list(reversed(roll(bottom_radius, z_bot, False)))
    else:
        rings.append((0.0, z_bot))
    verts = []
    for inset, z in rings:
        Q = P - N * inset
        verts.extend((float(q[0]), float(q[1]), z) for q in Q)
    faces, smooth, mats = [], [], []
    R = len(rings)
    two = side_material is not None
    for r in range(R - 1):
        for k in range(n):
            a, b = r * n + k, r * n + (k + 1) % n
            c, d = (r + 1) * n + (k + 1) % n, (r + 1) * n + k
            faces.append((a, d, c, b))
            smooth.append(True)
            mats.append(1 if (two and r >= side_from) else 0)
    faces.append(tuple(range(n)))
    smooth.append(False)
    mats.append(0)
    base = len(verts)
    verts.extend(verts[(R - 1) * n:(R - 1) * n + n])
    faces.append(tuple(reversed(range(base, base + n))))
    smooth.append(False)
    mats.append(1 if two else 0)
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    me.polygons.foreach_set("use_smooth", smooth)
    me.polygons.foreach_set("material_index", mats)
    me.validate()
    me.update()
    ob = bpy.data.objects.new(name, me)
    if material is not None:
        me.materials.append(material)
    if side_material is not None:
        me.materials.append(side_material)
    link(ob)
    return ob


def fillet(points, radii, arc_steps=24, count=None):
    """Round each corner of a CCW polygon; radii is a number or a list."""
    P = [np.array(p, dtype=np.float64) for p in points]
    n = len(P)
    if np.isscalar(radii):
        radii = [radii] * n
    out = []
    for i in range(n):
        a, b, c = P[i - 1], P[i], P[(i + 1) % n]
        r = radii[i]
        u = (a - b) / np.linalg.norm(a - b)
        v = (c - b) / np.linalg.norm(c - b)
        ang = math.acos(max(-1.0, min(1.0, float(u @ v))))
        if r <= 0 or ang > math.pi - 1e-6:
            out.append(b)
            continue
        t = r / math.tan(ang / 2)
        p0, p1 = b + u * t, b + v * t
        bis = (u + v) / np.linalg.norm(u + v)
        centre = b + bis * (r / math.sin(ang / 2))
        a0 = math.atan2(*(p0 - centre)[::-1])
        a1 = math.atan2(*(p1 - centre)[::-1])
        cross = u[0] * v[1] - u[1] * v[0]
        # convex corner (CCW turn left) sweeps CCW; concave sweeps CW
        if cross < 0:   # left turn
            while a1 < a0:
                a1 += 2 * math.pi
        else:
            while a1 > a0:
                a1 -= 2 * math.pi
        for k in range(arc_steps + 1):
            t_ = a0 + (a1 - a0) * k / arc_steps
            out.append(centre + r * np.array([math.cos(t_), math.sin(t_)]))
    out = np.array(out)
    return resample_closed(out, count) if count else out


def prism(name, outline, z0, z1, material=None):
    """Straight extrusion of any simple CCW polygon (may be concave)."""
    P = [tuple(map(float, p)) for p in outline]
    n = len(P)
    verts = [(x, y, z0) for x, y in P] + [(x, y, z1) for x, y in P]
    faces = [tuple(reversed(range(n))), tuple(range(n, 2 * n))]
    for k in range(n):
        a, b = k, (k + 1) % n
        faces.append((a, b, n + b, n + a))
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    me.validate()
    me.update()
    ob = bpy.data.objects.new(name, me)
    if material is not None:
        me.materials.append(material)
    link(ob)
    return ob


def bevel(ob, width, segments=1, profile=0.5, smooth=False, angle=30.0, material_index=-1):
    """Bevel every sharp edge. material_index >= 0 gives the bevel faces
    that slot of the object's materials (e.g. polished chamfers)."""
    m = ob.modifiers.new("Bevel", "BEVEL")
    m.width = width
    m.segments = segments
    m.profile = profile
    m.limit_method = "ANGLE"
    m.angle_limit = math.radians(angle)
    m.miter_outer = "MITER_ARC"
    m.material = material_index
    if smooth:
        ob.data.polygons.foreach_set("use_smooth", [True] * len(ob.data.polygons))
        m.harden_normals = True
    return m


def h_outline(w, h, stem, bar, bar_y=0.0, bar_inset=0.0):
    """CCW outline of a block H centred at the origin."""
    x0, x1, y0, y1 = -w / 2, w / 2, -h / 2, h / 2
    s = stem
    b0, b1 = bar_y - bar / 2, bar_y + bar / 2
    return [(x0, y0), (x0 + s, y0), (x0 + s, b0), (x1 - s, b0), (x1 - s, y0),
            (x1, y0), (x1, y1), (x1 - s, y1), (x1 - s, b1), (x0 + s, b1),
            (x0 + s, y1), (x0, y1)]


def boolean(ob, cutter, op="DIFFERENCE"):
    m = ob.modifiers.new("Bool", "BOOLEAN")
    m.operation = op
    m.object = cutter
    m.solver = "EXACT"
    try:
        m.material_mode = "TRANSFER"
    except (AttributeError, TypeError):
        pass
    cutter.hide_render = True
    cutter.display_type = "WIRE"
    cutter.parent = ob  # keeps cutting wherever the object moves
    return m


def tile(material, rim_material=None, radius=0.05, depth=0.3, lens=LENS, bleed=1.0):
    """The bevelled squircle tile whose silhouette exactly fills the frame.

    bleed > 1 grows it past the frame, so no edge shows and the platform's own mask makes the shape
    (1.15 covers the frame's corners at n = 5)."""
    d = cam_distance(FRAME, lens)
    a = (FRAME / 2) * (d + radius) / d * bleed  # bevel foot projects onto the edge
    return rounded_slab("Tile", superellipse(a, a), 0.0, depth, radius, segs=14,
                        material=material, side_material=rim_material)


# ---------------------------------------------------------------------------
# Materials

def principled(name, color, metallic=0.0, roughness=0.4, aniso=0.0,
               coat=0.0, coat_roughness=0.05, spec=0.5, ior=1.5):
    m = bpy.data.materials.new(name)
    p = m.node_tree.nodes.get("Principled BSDF")
    p.inputs["Base Color"].default_value = hex_lin(color)
    p.inputs["Metallic"].default_value = metallic
    p.inputs["Roughness"].default_value = roughness
    p.inputs["Specular IOR Level"].default_value = spec
    p.inputs["IOR"].default_value = ior
    if aniso:
        p.inputs["Anisotropic"].default_value = aniso
    if coat:
        p.inputs["Coat Weight"].default_value = coat
        p.inputs["Coat Roughness"].default_value = coat_roughness
    return m


def brushed(name, color, metallic=1.0, roughness=0.32, aniso=0.7, direction="x",
            grain=0.06, coat=0.0, coat_roughness=0.05, spec=0.5):
    """Brushed metal. direction: 'x' or 'y' for linear, 'radial' for circular."""
    m = principled(name, color, metallic, roughness, aniso, coat, coat_roughness, spec)
    nt = m.node_tree
    p = nt.nodes.get("Principled BSDF")
    tc = nt.nodes.new("ShaderNodeTexCoord")
    if direction in ("x", "y"):
        vec = nt.nodes.new("ShaderNodeCombineXYZ")
        vec.inputs["X" if direction == "x" else "Y"].default_value = 1.0
        vt = nt.nodes.new("ShaderNodeVectorTransform")
        vt.vector_type = "VECTOR"
        vt.convert_from = "OBJECT"
        vt.convert_to = "WORLD"
        nt.links.new(vec.outputs[0], vt.inputs[0])
        nt.links.new(vt.outputs[0], p.inputs["Tangent"])
    else:  # circular graining around the object's Z axis
        tg = nt.nodes.new("ShaderNodeTangent")
        tg.direction_type = "RADIAL"
        tg.axis = "Z"
        nt.links.new(tg.outputs[0], p.inputs["Tangent"])
    if grain:
        # Fine streaks across the brushing direction modulate the roughness.
        mp = nt.nodes.new("ShaderNodeMapping")
        nz = nt.nodes.new("ShaderNodeTexNoise")
        nz.inputs["Scale"].default_value = 9.0
        nz.inputs["Detail"].default_value = 6.0
        if direction == "x":
            mp.inputs["Scale"].default_value = (0.02, 60.0, 1.0)
            nt.links.new(tc.outputs["Object"], mp.inputs[0])
        elif direction == "y":
            mp.inputs["Scale"].default_value = (60.0, 0.02, 1.0)
            nt.links.new(tc.outputs["Object"], mp.inputs[0])
        else:
            # radius only: concentric rings
            sep = nt.nodes.new("ShaderNodeSeparateXYZ")
            ln = nt.nodes.new("ShaderNodeVectorMath")
            ln.operation = "LENGTH"
            cmb = nt.nodes.new("ShaderNodeCombineXYZ")
            nt.links.new(tc.outputs["Object"], sep.inputs[0])
            nt.links.new(tc.outputs["Object"], ln.inputs[0])
            nt.links.new(ln.outputs["Value"], cmb.inputs["X"])
            nt.links.new(cmb.outputs[0], mp.inputs[0])
            mp.inputs["Scale"].default_value = (60.0, 1.0, 1.0)
        nt.links.new(mp.outputs[0], nz.inputs["Vector"])
        mr = nt.nodes.new("ShaderNodeMapRange")
        mr.inputs["From Min"].default_value = 0.3
        mr.inputs["From Max"].default_value = 0.7
        mr.inputs["To Min"].default_value = roughness - grain
        mr.inputs["To Max"].default_value = roughness + grain
        nt.links.new(nz.outputs["Fac"], mr.inputs["Value"])
        nt.links.new(mr.outputs["Result"], p.inputs["Roughness"])
    return m


def emission_panel(name, location, size, strength, target=(0, 0, 0), color="#ffffff",
                   gradient=None):
    """An emissive rectangle seen only in reflections and as light.

    gradient: None, or (axis, lo, hi) to fade strength across the panel's local
    'x' or 'y' from factor lo to hi.
    """
    w, h = size
    me = bpy.data.meshes.new(name)
    me.from_pydata([(-w / 2, -h / 2, 0), (w / 2, -h / 2, 0), (w / 2, h / 2, 0), (-w / 2, h / 2, 0)],
                   [], [(0, 1, 2, 3)])
    ob = bpy.data.objects.new(name, me)
    ob.location = location
    d = Vector(target) - Vector(location)
    ob.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()  # face the target
    m = bpy.data.materials.new(name + "Mat")
    nt = m.node_tree
    nt.nodes.clear()
    em = nt.nodes.new("ShaderNodeEmission")
    em.inputs["Color"].default_value = hex_lin(color)
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    nt.links.new(em.outputs[0], out.inputs["Surface"])
    if gradient:
        axis, lo, hi = gradient
        tc = nt.nodes.new("ShaderNodeTexCoord")
        sep = nt.nodes.new("ShaderNodeSeparateXYZ")
        mr = nt.nodes.new("ShaderNodeMapRange")
        span = w if axis == "x" else h
        mr.inputs["From Min"].default_value = -span / 2
        mr.inputs["From Max"].default_value = span / 2
        mr.inputs["To Min"].default_value = strength * lo
        mr.inputs["To Max"].default_value = strength * hi
        mr.interpolation_type = "SMOOTHSTEP"
        nt.links.new(tc.outputs["Object"], sep.inputs[0])
        nt.links.new(sep.outputs["X" if axis == "x" else "Y"], mr.inputs["Value"])
        nt.links.new(mr.outputs["Result"], em.inputs["Strength"])
    else:
        em.inputs["Strength"].default_value = strength
    me.materials.append(m)
    ob.visible_camera = False
    ob.visible_shadow = False
    link(ob)
    return ob


def reflect_panel(name, rotation_euler, strength, size=(4.0, 4.0), distance=6.0,
                  at=(0.0, 0.0, 0.0), gradient=None, color="#ffffff", offset=(0.0, 0.0)):
    """A softbox placed where the camera sees itself reflected in a flat face.

    rotation_euler is the face's rotation (its normal is local +Z); `offset`
    slides the panel across the reflection (in its own x/y) so an edge of a
    gradient can be positioned on the face.
    """
    from mathutils import Euler
    n = Euler(rotation_euler).to_matrix() @ Vector((0, 0, 1))
    eye = Vector((0, 0, cam_distance()))
    d = (Vector(at) - eye).normalized()
    r = d - 2 * d.dot(n) * n
    loc = Vector(at) + r * distance
    ob = emission_panel(name, loc, size, strength, target=at, color=color, gradient=gradient)
    bpy.context.view_layer.update()
    ob.location += ob.matrix_world.to_3x3() @ Vector((offset[0], offset[1], 0.0))
    return ob


def light_only(emitter, receivers):
    """Light linking: `emitter` lights (and is reflected by) only `receivers`."""
    coll = bpy.data.collections.new(emitter.name + "Receivers")
    for ob in receivers:
        coll.objects.link(ob)
    emitter.light_linking.receiver_collection = coll
    return coll


def area_light(name, location, power, size=(2.0, 2.0), target=(0, 0, 0), color="#ffffff",
               spread=180.0):
    data = bpy.data.lights.new(name, "AREA")
    data.energy = power
    data.shape = "RECTANGLE"
    data.size, data.size_y = size
    data.color = hex_lin(color)[:3]
    data.spread = math.radians(spread)
    ob = bpy.data.objects.new(name, data)
    ob.location = location
    ik.aim(ob, target)
    link(ob)
    return ob


def world(color="#ffffff", strength=0.02):
    return ik.make_world(bpy.context.scene, color, strength)


def world_studio(strength=1.0, band=(0.02, 0.16, 0.42), overhead=0.03, floor=0.0,
                 key_dir=(-0.45, 0.9), az_min=0.25, color="#ffffff"):
    """A black studio with a soft horizon band of light all the way round.

    Bevels and chamfers reflect this band, so every edge carries a thin
    highlight; the band is brightest toward `key_dir` (x, y) so edges facing
    the upper left read brightest. Flat faces facing the camera reflect the
    dim `overhead` value and stay black.
    """
    w = bpy.data.worlds.new("Studio")
    bpy.context.scene.world = w
    nt = w.node_tree
    nt.nodes.clear()
    tc = nt.nodes.new("ShaderNodeTexCoord")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    nt.links.new(tc.outputs["Generated"], sep.inputs[0])
    # Elevation profile.
    ramp = nt.nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.interpolation = "EASE"
    els = ramp.color_ramp.elements
    lo, peak, hi = band
    els[0].position = 0.0
    els[0].color = (floor, floor, floor, 1)
    els[1].position = 1.0
    els[1].color = (overhead, overhead, overhead, 1)
    for pos, val in ((0.47, floor), (0.5 + lo / 2, 0.15), (0.5 + peak / 2, 1.0), (0.5 + hi / 2, 0.22),
                     (0.5 + min(0.95, hi + 0.3) / 2, overhead)):
        e = els.new(pos)
        e.color = (val, val, val, 1)
    to01 = nt.nodes.new("ShaderNodeMapRange")  # z in [-1, 1] -> [0, 1]
    to01.inputs["From Min"].default_value = -1.0
    to01.inputs["From Max"].default_value = 1.0
    nt.links.new(sep.outputs["Z"], to01.inputs["Value"])
    nt.links.new(to01.outputs["Result"], ramp.inputs["Fac"])
    # Azimuth weighting toward the key side.
    kx, ky = key_dir
    kl = math.hypot(kx, ky)
    dot = nt.nodes.new("ShaderNodeVectorMath")
    dot.operation = "DOT_PRODUCT"
    dot.inputs[1].default_value = (kx / kl, ky / kl, 0.0)
    nt.links.new(tc.outputs["Generated"], dot.inputs[0])
    az = nt.nodes.new("ShaderNodeMapRange")
    az.interpolation_type = "SMOOTHSTEP"
    az.inputs["From Min"].default_value = -1.0
    az.inputs["From Max"].default_value = 1.0
    az.inputs["To Min"].default_value = az_min
    az.inputs["To Max"].default_value = 1.0
    nt.links.new(dot.outputs["Value"], az.inputs["Value"])
    mul = nt.nodes.new("ShaderNodeMath")
    mul.operation = "MULTIPLY"
    nt.links.new(ramp.outputs["Color"], mul.inputs[0])
    nt.links.new(az.outputs["Result"], mul.inputs[1])
    bg = nt.nodes.new("ShaderNodeBackground")
    bg.inputs["Color"].default_value = hex_lin(color)
    sc = nt.nodes.new("ShaderNodeMath")
    sc.operation = "MULTIPLY"
    sc.inputs[1].default_value = strength
    nt.links.new(mul.outputs[0], sc.inputs[0])
    nt.links.new(sc.outputs[0], bg.inputs["Strength"])
    out = nt.nodes.new("ShaderNodeOutputWorld")
    nt.links.new(bg.outputs[0], out.inputs["Surface"])
    return w


# ---------------------------------------------------------------------------
# Image helpers

def _srgb_to_lin(a):
    return np.where(a <= 0.04045, a / 12.92, ((a + 0.055) / 1.055) ** 2.4)


def _lin_to_srgb(a):
    a = np.clip(a, 0.0, 1.0)
    return np.where(a <= 0.0031308, a * 12.92, 1.055 * a ** (1 / 2.4) - 0.055)


def _resample_matrix(n_in, n_out):
    scale = n_in / n_out
    support = max(scale, 1.0)
    centers = (np.arange(n_out) + 0.5) * scale - 0.5
    j = np.arange(n_in)[None, :]
    w = np.maximum(0.0, 1.0 - np.abs(j - centers[:, None]) / support)
    return (w / w.sum(axis=1, keepdims=True)).astype(np.float32)


def resize(img, size):
    """Linear-light triangle-filter resize of an sRGB HxWxC float image."""
    A = _resample_matrix(img.shape[0], size)
    B = _resample_matrix(img.shape[1], size)
    lin = img.copy()
    lin[..., :3] = _srgb_to_lin(img[..., :3])
    out = np.tensordot(A, lin, axes=(1, 0))              # size x W x C
    out = np.tensordot(out, B, axes=(1, 1)).transpose(0, 2, 1)
    out[..., :3] = _lin_to_srgb(out[..., :3])
    return np.clip(out, 0.0, 1.0)


def make_mac(ios_path, mac_path):
    """The iOS artwork, scaled to 824 px and placed in the macOS squircle."""
    art = ik.load_rgba(ios_path)
    small = resize(art, 824)
    small[..., 3] = 1.0
    tmp = mac_path + ".art.png"
    ik.save_rgba(small, tmp, alpha=False)
    ik.make_mac_icon(tmp, mac_path)
    os.remove(tmp)


# ---------------------------------------------------------------------------
# Framing

def world_points(objects):
    dg = bpy.context.evaluated_depsgraph_get()
    chunks = []
    for ob in objects:
        oe = ob.evaluated_get(dg)
        me = oe.to_mesh()
        co = np.empty(len(me.vertices) * 3)
        me.vertices.foreach_get("co", co)
        M = np.array(oe.matrix_world)
        chunks.append(co.reshape(-1, 3) @ M[:3, :3].T + M[:3, 3])
        oe.to_mesh_clear()
    return np.vstack(chunks)


def lift(objects, clearance):
    """Raise top-level objects so their lowest point floats `clearance`
    above the tile (z = 0)."""
    bpy.context.view_layer.update()
    dz = clearance - world_points(objects)[:, 2].min()
    for ob in objects:
        if ob.parent is None:
            ob.location.z += dz
    bpy.context.view_layer.update()
    return dz


def center_in_frame(objects, nudge=(0.0, 0.0), frame=FRAME, lens=LENS):
    """Move objects so their silhouette, as the icon camera sees it, is
    centred on `nudge` (in tile units, +y up)."""
    d = cam_distance(frame, lens)
    for _ in range(3):
        bpy.context.view_layer.update()
        P = world_points(objects)
        k = d / (d - P[:, 2])
        x, y = P[:, 0] * k, P[:, 1] * k
        cx = (x.min() + x.max()) / 2 - nudge[0]
        cy = (y.min() + y.max()) / 2 - nudge[1]
        s = (d - P[:, 2].mean()) / d
        for ob in objects:
            if ob.parent is None:
                ob.location.x -= cx * s
                ob.location.y -= cy * s
    bpy.context.view_layer.update()
    P = world_points(objects)
    k = d / (d - P[:, 2])
    x, y = P[:, 0] * k, P[:, 1] * k
    print("MARK %.0f%% x %.0f%% of the tile" % (50 * (x.max() - x.min()), 50 * (y.max() - y.min())))


# ---------------------------------------------------------------------------
# Driver

def render(path, res, samples, transparent=False, exposure=0.0, look="Medium High Contrast"):
    scene = bpy.context.scene
    ik.setup_cycles(scene, res, samples, transparent=transparent)
    scene.cycles.adaptive_threshold = 0.004
    scene.cycles.sample_clamp_indirect = 10.0
    scene.render.image_settings.color_depth = "8"
    colour_management(scene, exposure, look)
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)


def run(build, out_dir, samples=128, mark_margin=0.08, exposure=0.0,
        look="Medium High Contrast", mark_lens=120.0, nudge=(0.0, 0.0), clearance=None):
    """build(mode) populates a fresh scene and returns the mark's objects.

    mode "icon": tile + object + lights.  mode "mark": object + lights only.
    """
    opts = ik.cli_options()
    spp = opts["samples"] or (48 if opts["preview"] else samples)
    only = opts["only"] or ["ios", "mac", "mark"]
    out_dir = opts["out"] or out_dir
    os.makedirs(out_dir, exist_ok=True)
    ik.DENOISE = opts["denoise"]
    res = 512 if opts["preview"] else 1024
    ios = os.path.join(out_dir, "ios-1024.png")

    if "ios" in only:
        new_scene()
        marks = build("icon")
        if clearance is not None:
            lift(marks, clearance)
        center_in_frame(marks, nudge)
        camera(bpy.context.scene)
        render(ios, res, spp, exposure=exposure, look=look)
    if "mac" in only and os.path.exists(ios):
        make_mac(ios, os.path.join(out_dir, "mac-1024.png"))
    if "mark" in only:
        new_scene()
        marks = build("mark")
        lo, hi = ik.world_bbox(marks)
        size = max(hi[0] - lo[0], hi[1] - lo[1])
        cx, cy = (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2
        camera(bpy.context.scene, size * (1 + 2 * mark_margin), (cx, cy), hi[2], lens=mark_lens)
        render(os.path.join(out_dir, "mark-512.png"), int(os.environ.get("MARK_RES", res // 2)), spp, transparent=True,
               exposure=exposure, look=look)
