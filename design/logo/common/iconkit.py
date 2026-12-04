"""Shared helpers for the Hench icon scenes.

Each concept's scene.py imports this module, builds its geometry and calls
`render_all`, which writes:

    ios-1024.png   1024x1024, opaque, full-bleed (iOS rounds the corners)
    mac-1024.png   1024x1024, transparent, art inside an 824 px squircle with
                   Apple's 100 px margin and a soft drop shadow
    mark-512.png   the mark alone on a transparent background

Run headless, from anywhere:

    /Applications/Blender.app/Contents/MacOS/Blender --background \
        --python design/logo/concept-N/scene.py [-- --preview] [-- --only ios]

Everything here is plain bpy + numpy (bundled with Blender), so no extra
packages are needed.
"""

import math
import os
import sys

import bpy
import numpy as np
from mathutils import Vector

# ---------------------------------------------------------------------------
# Command line

def cli_options():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    opts = {"preview": False, "only": None, "samples": None, "denoise": True,
            "out": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--preview":
            opts["preview"] = True
        elif a == "--only":
            opts["only"] = argv[i + 1].split(",")
            i += 1
        elif a == "--samples":
            opts["samples"] = int(argv[i + 1])
            i += 1
        elif a == "--no-denoise":
            opts["denoise"] = False
        elif a == "--out":  # write renders somewhere else (for experiments)
            opts["out"] = argv[i + 1]
            i += 1
        i += 1
    return opts


# ---------------------------------------------------------------------------
# Colour

def srgb_to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def hex_lin(h, a=1.0):
    h = h.lstrip("#")
    r, g, b = (int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))
    return (srgb_to_linear(r), srgb_to_linear(g), srgb_to_linear(b), a)


# ---------------------------------------------------------------------------
# Scene

def reset_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    return bpy.context.scene


DENOISE = True


def setup_cycles(scene, res, samples, transparent=False):
    scene.render.engine = "CYCLES"
    try:
        prefs = bpy.context.preferences.addons["cycles"].preferences
        prefs.compute_device_type = "METAL"
        prefs.get_devices()
        for d in prefs.devices:
            d.use = d.type == "METAL"
        scene.cycles.device = "GPU"
    except Exception as exc:  # falls back to CPU
        print("GPU setup failed, using CPU:", exc)
    c = scene.cycles
    c.samples = samples
    c.use_adaptive_sampling = True
    c.adaptive_threshold = 0.005
    c.use_denoising = DENOISE
    c.denoiser = "OPENIMAGEDENOISE"
    c.max_bounces = 8
    c.diffuse_bounces = 4
    c.glossy_bounces = 4
    c.transparent_max_bounces = 4
    c.sample_clamp_indirect = 4.0
    r = scene.render
    r.resolution_x = res
    r.resolution_y = res
    r.resolution_percentage = 100
    r.film_transparent = transparent
    r.filter_size = 1.2
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA" if transparent else "RGB"
    r.image_settings.color_depth = "8"
    r.image_settings.compression = 90
    vs = scene.view_settings
    vs.view_transform = "Standard"
    vs.look = "None"
    vs.exposure = 0.0
    vs.gamma = 1.0
    scene.display_settings.display_device = "sRGB"
    scene.sequencer_colorspace_settings.name = "sRGB"


def link(obj, scene=None):
    (scene or bpy.context.scene).collection.objects.link(obj)
    return obj


def make_camera(scene, ortho_scale=2.0, center=(0.0, 0.0)):
    data = bpy.data.cameras.new("Camera")
    data.type = "ORTHO"
    data.ortho_scale = ortho_scale
    data.clip_start = 0.1
    data.clip_end = 100.0
    cam = bpy.data.objects.new("Camera", data)
    cam.location = (center[0], center[1], 20.0)
    link(cam, scene)
    scene.camera = cam
    return cam


def aim(obj, target=(0, 0, 0)):
    d = Vector(target) - obj.location
    obj.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()


def make_world(scene, color="#ffffff", strength=0.6):
    w = bpy.data.worlds.new("World")
    scene.world = w
    nt = w.node_tree
    bg = nt.nodes.get("Background") or nt.nodes.new("ShaderNodeBackground")
    bg.inputs["Color"].default_value = hex_lin(color)
    bg.inputs["Strength"].default_value = strength
    out = nt.nodes.get("World Output") or nt.nodes.new("ShaderNodeOutputWorld")
    nt.links.new(bg.outputs[0], out.inputs[0])
    return w


def sun(name, direction_from, strength, angle_deg=30.0, color="#ffffff"):
    """A sun light shining *from* the given direction toward the origin."""
    data = bpy.data.lights.new(name, "SUN")
    data.energy = strength
    data.angle = math.radians(angle_deg)
    data.color = hex_lin(color)[:3]
    ob = bpy.data.objects.new(name, data)
    ob.location = Vector(direction_from).normalized() * 10
    aim(ob)
    link(ob)
    return ob


def area(name, location, power, size=4.0, color="#ffffff", target=(0, 0, 0)):
    data = bpy.data.lights.new(name, "AREA")
    data.energy = power
    data.shape = "DISK"
    data.size = size
    data.color = hex_lin(color)[:3]
    ob = bpy.data.objects.new(name, data)
    ob.location = location
    aim(ob, target)
    link(ob)
    return ob


def studio_lighting(world=0.55, key=0.45, key_from=(-0.55, 0.75, 1.0),
                    key_angle=28.0, rim=0.0):
    """Soft top-left key, even ambient fill, optional glossy rim from below.

    `world` and `key` are what each adds to an unshadowed, upward-facing
    backdrop, so world + key = 1.0 renders the backdrop at exactly its albedo
    (Cycles divides sun strength by pi; the key also hits at an angle).
    """
    make_world(bpy.context.scene, "#ffffff", world)
    cos = Vector((0, 0, 1)).dot(Vector(key_from).normalized())
    sun("Key", key_from, key * math.pi / cos, key_angle)
    if rim:
        sun("Rim", (0.6, -0.8, 0.45), rim, 20.0)


# ---------------------------------------------------------------------------
# Materials

def _principled(name):
    m = bpy.data.materials.new(name)
    nt = m.node_tree
    p = nt.nodes.get("Principled BSDF")
    return m, nt, p


def clay(name, color, roughness=0.45, coat=0.0, coat_roughness=0.12,
         sss=0.0, sheen=0.0, specular=0.5):
    m, nt, p = _principled(name)
    p.inputs["Base Color"].default_value = hex_lin(color)
    p.inputs["Roughness"].default_value = roughness
    p.inputs["Specular IOR Level"].default_value = specular
    if coat:
        p.inputs["Coat Weight"].default_value = coat
        p.inputs["Coat Roughness"].default_value = coat_roughness
    if sss:
        p.inputs["Subsurface Weight"].default_value = sss
        p.inputs["Subsurface Radius"].default_value = (1.0, 0.45, 0.3)
        p.inputs["Subsurface Scale"].default_value = 0.04
    if sheen:
        p.inputs["Sheen Weight"].default_value = sheen
    return m


def backdrop_material(name, top, bottom, glow=None, glow_strength=0.0):
    """Diffuse backdrop with a vertical gradient (top -> bottom) in view space.

    The plane spans the camera frame; Y = +1 is the top edge.
    """
    m = bpy.data.materials.new(name)
    nt = m.node_tree
    nt.nodes.clear()
    tc = nt.nodes.new("ShaderNodeTexCoord")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    mr = nt.nodes.new("ShaderNodeMapRange")
    mr.inputs["From Min"].default_value = -1.0
    mr.inputs["From Max"].default_value = 1.0
    ramp = nt.nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.interpolation = "EASE"
    ramp.color_ramp.elements[0].color = hex_lin(bottom)
    ramp.color_ramp.elements[1].color = hex_lin(top)
    dif = nt.nodes.new("ShaderNodeBsdfDiffuse")
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    nt.links.new(tc.outputs["Object"], sep.inputs[0])
    nt.links.new(sep.outputs["Y"], mr.inputs["Value"])
    nt.links.new(mr.outputs["Result"], ramp.inputs["Fac"])
    nt.links.new(ramp.outputs["Color"], dif.inputs["Color"])
    nt.links.new(dif.outputs[0], out.inputs["Surface"])
    return m


def backdrop(top, bottom, size=8.0):
    me = bpy.data.meshes.new("Backdrop")
    s = size / 2
    me.from_pydata([(-s, -s, 0), (s, -s, 0), (s, s, 0), (-s, s, 0)], [], [(0, 1, 2, 3)])
    ob = bpy.data.objects.new("Backdrop", me)
    ob.data.materials.append(backdrop_material("BackdropMat", top, bottom))
    link(ob)
    return ob


# ---------------------------------------------------------------------------
# Geometry: metaball "clay" strokes

CHAIN_SPACING = 0.1          # ball spacing as a fraction of the ball radius
CHAIN_TUBE = 0.773           # tube radius / ball radius for that spacing


def metaball(name, material, resolution=0.006, threshold=0.6):
    mb = bpy.data.metaballs.new(name)
    mb.resolution = resolution * 3
    mb.render_resolution = resolution
    mb.threshold = threshold
    ob = bpy.data.objects.new(name, mb)
    ob.data.materials.append(material)
    link(ob)
    return ob


def ball(ob, co, radius, kind="BALL", size=None, rotation=None, stiffness=2.0,
         negative=False):
    el = ob.data.elements.new(type=kind)
    el.co = co
    el.radius = radius
    el.stiffness = stiffness
    el.use_negative = negative
    if size is not None:
        el.size_x, el.size_y, el.size_z = size
    if rotation is not None:
        el.rotation = rotation
    return el


def sample_polyline(points, step):
    """Evenly spaced samples along a 3D polyline (list of tuples)."""
    pts = [Vector(p) for p in points]
    out = [pts[0].copy()]
    carry = 0.0
    for a, b in zip(pts, pts[1:]):
        seg = (b - a)
        L = seg.length
        t = step - carry
        while t <= L + 1e-9:
            out.append(a + seg * (t / L))
            t += step
        carry = L - (t - step)
    if (out[-1] - pts[-1]).length > step * 0.25:
        out.append(pts[-1].copy())
    return out


def stroke(ob, points, tube_radius, taper_end=None, profile=None):
    """A soft tube along a polyline, made of a dense chain of metaballs.

    tube_radius: radius of the tube (constant unless one of the below is set)
    taper_end:   tube radius at the last point (linear taper from the first)
    profile:     function t in [0, 1] -> tube radius, overriding both

    Each ball is spaced at CHAIN_SPACING x its own radius, which keeps the
    calibrated tube/ball ratio (CHAIN_TUBE) true locally along the stroke.
    """
    if profile is None:
        if taper_end is None:
            profile = lambda t: tube_radius  # noqa: E731
        else:
            profile = lambda t: tube_radius + (taper_end - tube_radius) * t  # noqa: E731
    fine = sample_polyline(points, 0.002)
    cum = [0.0]
    for a, b in zip(fine, fine[1:]):
        cum.append(cum[-1] + (b - a).length)
    total = cum[-1]
    placed = []
    d, j = 0.0, 0
    while True:
        while j < len(cum) - 2 and cum[j + 1] < d:
            j += 1
        seg = cum[j + 1] - cum[j] if j + 1 < len(cum) else 0.0
        f = (d - cum[j]) / seg if seg > 0 else 0.0
        p = fine[j].lerp(fine[min(j + 1, len(fine) - 1)], min(max(f, 0.0), 1.0))
        r = profile(d / total if total > 0 else 0.0)
        R = r / CHAIN_TUBE
        ball(ob, (p.x, p.y, p.z), R)
        placed.append(p)
        if d >= total:
            break
        d = min(total, d + R * CHAIN_SPACING)
    return placed


def arc_points(center, radius, a0_deg, a1_deg, n=48, z=0.0):
    cx, cy = center
    return [(cx + radius * math.cos(math.radians(a0_deg + (a1_deg - a0_deg) * i / (n - 1))),
             cy + radius * math.sin(math.radians(a0_deg + (a1_deg - a0_deg) * i / (n - 1))), z)
            for i in range(n)]


def quad_bezier(p0, p1, p2, n=48):
    out = []
    for i in range(n):
        t = i / (n - 1)
        out.append(tuple((1 - t) ** 2 * a + 2 * (1 - t) * t * b + t ** 2 * c
                         for a, b, c in zip(p0, p1, p2)))
    return out


def uv_blob(name, material, location, scale, segments=64, rings=32, rotation=(0, 0, 0)):
    import bmesh
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=segments, v_segments=rings, radius=1.0)
    for f in bm.faces:
        f.smooth = True
    bm.to_mesh(me)
    bm.free()
    ob = bpy.data.objects.new(name, me)
    ob.location = location
    ob.scale = scale
    ob.rotation_euler = rotation
    ob.data.materials.append(material)
    link(ob)
    return ob


def upright_rotation(normal):
    """Rotation whose local Z follows `normal` and local Y stays screen-up."""
    from mathutils import Matrix
    z = Vector(normal).normalized()
    y = Vector((0, 1, 0))
    y = (y - z * y.dot(z)).normalized()
    x = y.cross(z)
    return Matrix((x, y, z)).transposed().to_euler()


class Surface:
    """Ray-cast onto an object from the camera side to place details on it."""

    def __init__(self, ob):
        from mathutils.bvhtree import BVHTree
        dg = bpy.context.evaluated_depsgraph_get()
        self.tree = BVHTree.FromObject(ob, dg)
        self.mw = ob.matrix_world.copy()
        self.mwi = self.mw.inverted()

    def at(self, x, y, lift=0.0):
        o = self.mwi @ Vector((x, y, 50.0))
        d = (self.mwi.to_3x3() @ Vector((0, 0, -1))).normalized()
        loc, nor, _, _ = self.tree.ray_cast(o, d)
        if loc is None:
            raise ValueError("no surface at %.3f, %.3f" % (x, y))
        p = self.mw @ loc
        n = (self.mwi.to_3x3().transposed() @ nor).normalized()
        return p + n * lift, n


# ---------------------------------------------------------------------------
# Framing

def world_bbox(objects):
    dg = bpy.context.evaluated_depsgraph_get()
    lo = np.array([1e9, 1e9, 1e9])
    hi = -lo
    for ob in objects:
        oe = ob.evaluated_get(dg)
        try:
            me = oe.to_mesh()
        except RuntimeError:
            continue
        if me is None or len(me.vertices) == 0:
            oe.to_mesh_clear()
            continue
        co = np.empty(len(me.vertices) * 3)
        me.vertices.foreach_get("co", co)
        co = co.reshape(-1, 3)
        M = np.array(oe.matrix_world)
        co = co @ M[:3, :3].T + M[:3, 3]
        lo = np.minimum(lo, co.min(0))
        hi = np.maximum(hi, co.max(0))
        oe.to_mesh_clear()
    return lo, hi


# ---------------------------------------------------------------------------
# Image I/O and compositing (numpy, top-to-bottom row order)

def load_rgba(path):
    img = bpy.data.images.load(path, check_existing=False)
    w, h = img.size
    a = np.empty(w * h * 4, dtype=np.float32)
    img.pixels.foreach_get(a)
    bpy.data.images.remove(img)
    return np.flipud(a.reshape(h, w, 4)).copy()


def save_rgba(arr, path, alpha=True):
    h, w, _ = arr.shape
    img = bpy.data.images.new("out", w, h, alpha=alpha)
    img.alpha_mode = "STRAIGHT"
    img.pixels.foreach_set(np.flipud(np.clip(arr, 0, 1)).astype(np.float32).ravel())
    img.filepath_raw = path
    img.file_format = "PNG"
    img.save()
    bpy.data.images.remove(img)


def squircle_mask(canvas=1024, box=824, n=5.0, ss=4, offset=(0, 0)):
    """Anti-aliased superellipse |x|^n + |y|^n <= 1 (Apple-like icon shape)."""
    N = canvas * ss
    c = (np.arange(N, dtype=np.float32) + 0.5) / ss - canvas / 2.0
    half = box / 2.0
    u = np.abs(c - offset[0]) / half
    v = np.abs(c - offset[1]) / half
    inside = (u[None, :] ** n + v[:, None] ** n) <= 1.0
    return inside.reshape(canvas, ss, canvas, ss).mean(axis=(1, 3)).astype(np.float32)


def gaussian_blur(a, sigma):
    pad = int(4 * sigma) + 2
    ap = np.pad(a, pad)
    H, W = ap.shape
    fy = np.fft.fftfreq(H)[:, None]
    fx = np.fft.rfftfreq(W)[None, :]
    G = np.exp(-2.0 * (math.pi ** 2) * (sigma ** 2) * (fx ** 2 + fy ** 2))
    out = np.fft.irfft2(np.fft.rfft2(ap) * G, s=ap.shape)
    return out[pad:-pad, pad:-pad].astype(np.float32)


def shift_down(a, dy):
    out = np.zeros_like(a)
    out[dy:, :] = a[:-dy, :] if dy else a
    return out


def make_mac_icon(art_path, out_path, canvas=1024, box=824):
    """Place an opaque square render inside Apple's macOS squircle + shadow."""
    art = load_rgba(art_path)
    assert art.shape[0] == box, art.shape
    m = squircle_mask(canvas, box)
    off = (canvas - box) // 2
    rgb = np.zeros((canvas, canvas, 3), np.float32)
    rgb[off:off + box, off:off + box] = art[..., :3]
    # Two-layer shadow: a soft ambient one and a tighter contact one.
    s1 = gaussian_blur(shift_down(m, 12), 16.0) * 0.30
    s2 = gaussian_blur(shift_down(m, 3), 3.5) * 0.16
    sh = 1.0 - (1.0 - s1) * (1.0 - s2)
    alpha = m + sh * (1.0 - m)
    premul = rgb * m[..., None]           # shadow is black, adds no colour
    safe = np.where(alpha > 1e-6, alpha, 1.0)
    out = np.dstack([premul / safe[..., None], alpha])
    save_rgba(out, out_path)


def strip_alpha_check(path):
    a = load_rgba(path)
    return a.shape, float(a[..., 3].min())


# ---------------------------------------------------------------------------
# Driver

def render_to(path):
    scene = bpy.context.scene
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)


def recentre(objects, nudge=(0.0, 0.0)):
    lo, hi = world_bbox(objects)
    dx = nudge[0] - (lo[0] + hi[0]) / 2
    dy = nudge[1] - (lo[1] + hi[1]) / 2
    for ob in objects:
        if ob.parent is None:
            ob.location.x += dx
            ob.location.y += dy
    bpy.context.view_layer.update()


def render_all(build, out_dir, icon_scale=2.0, mark_margin=0.10, mark_center=None,
               samples=128, fit=None, nudge=(0.0, 0.0)):
    """build(mode) must reset/populate the scene and return (mark_objects, backdrop).

    mode is "icon" (full composition) or "mark" (standalone mark colours).
    """
    opts = cli_options()
    spp = opts["samples"] or (64 if opts["preview"] else samples)
    only = opts["only"] or ["ios", "mac", "mark"]
    out_dir = opts["out"] or out_dir
    os.makedirs(out_dir, exist_ok=True)
    scale = 0.5 if opts["preview"] else 1.0
    global DENOISE
    DENOISE = opts["denoise"]

    if "ios" in only or "mac" in only:
        marks, bd = build("icon")
        scene = bpy.context.scene
        recentre(marks, nudge)
        lo, hi = world_bbox(marks)
        if fit:  # mark's larger side fills this fraction of the frame
            icon_scale = max(hi[0] - lo[0], hi[1] - lo[1]) / fit
        make_camera(scene, icon_scale)
        if bd is not None:  # gradient spans exactly the frame
            bd.scale = (icon_scale / 2, icon_scale / 2, 1.0)
        print("MARK BBOX x[%.3f %.3f] y[%.3f %.3f] z[%.3f %.3f]" % (lo[0], hi[0], lo[1], hi[1], lo[2], hi[2]))
        print("MARK SIZE %.1f%% x %.1f%% of frame, centre (%.3f, %.3f)" % (
            100 * (hi[0] - lo[0]) / icon_scale, 100 * (hi[1] - lo[1]) / icon_scale,
            (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2))
        if "ios" in only:
            setup_cycles(scene, int(1024 * scale), spp, transparent=False)
            render_to(os.path.join(out_dir, "ios-1024.png"))
        if "mac" in only:
            setup_cycles(scene, int(824 * scale), spp, transparent=False)
            art = os.path.join(out_dir, "_mac-art-824.png")
            render_to(art)
            if not opts["preview"]:
                make_mac_icon(art, os.path.join(out_dir, "mac-1024.png"))
                os.remove(art)

    if "mark" in only:
        marks, bd = build("mark")
        scene = bpy.context.scene
        lo, hi = world_bbox(marks)
        size = max(hi[0] - lo[0], hi[1] - lo[1])
        cx, cy = ((lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2) if mark_center is None else mark_center
        make_camera(scene, size * (1 + 2 * mark_margin), (cx, cy))
        if bd is not None:
            # Keep the floor for bounce light and occlusion, but render a
            # clean cut-out: no shadow, nothing behind the mark.
            bd.visible_camera = False
        setup_cycles(scene, int(512 * scale), spp, transparent=True)
        render_to(os.path.join(out_dir, "mark-512.png"))
