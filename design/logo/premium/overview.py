"""Contact sheet for the premium Hench icons.

Every concept large and at 180, 64 and 32 px, as an iPhone icon (iOS-style
rounded mask over the full-bleed render) and as a Mac icon (its own squircle
and margin, as in the Dock), on a light and a dark background, with the
32 px icons also shown magnified, and the wordmarks at the bottom.

    python3 design/logo/premium/overview.py [output.png]

Needs Pillow. Reads concept-N/{ios-1024,mac-1024,mark-512}.png and
wordmark-{black,white}.png.
"""

import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
CONCEPTS = [
    ("concept-1", "1  Black-metal H", "Machined black aluminium, polished chamfers"),
    ("concept-2", "2  The metal card", "Brushed black PVD, steel edge, engraved H"),
    ("concept-3", "3  The gate", "Pillars, bridge and doorway in black ceramic"),
    ("concept-4", "4  The hallmark", "Black DLC seal, champagne edge and H"),
]
THEMES = [
    ("Light", (242, 242, 247), (28, 28, 30), (120, 120, 126)),
    ("Dark", (12, 12, 14), (240, 240, 242), (140, 140, 148)),
]
COL_W = 760
MARGIN = 80
SS = 4


def font(size, weight=400, width=100):
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    vals = []
    for ax in f.get_variation_axes():
        n = ax["name"].decode() if isinstance(ax["name"], bytes) else ax["name"]
        vals.append({"Weight": weight, "Width": width}.get(n, ax["default"]))
    f.set_variation_by_axes(vals)
    return f


def squircle(size, n=5.0):
    big = size * SS
    m = Image.new("L", (big, big), 0)
    px = m.load()
    h = big / 2.0
    for y in range(big):
        vn = (abs((y + 0.5) - h) / h) ** n
        if vn > 1:
            continue
        u = (1 - vn) ** (1.0 / n)
        for x in range(int(round(h - u * h)), int(round(h + u * h))):
            px[x, y] = 255
    return m.resize((size, size), Image.LANCZOS)


_MASKS = {}


def ios_icon(path, size):
    """The full-bleed render as a home screen shows it (rounded by iOS)."""
    im = Image.open(path).convert("RGB").resize((size, size), Image.LANCZOS).convert("RGBA")
    if size not in _MASKS:
        _MASKS[size] = squircle(size)
    im.putalpha(_MASKS[size])
    return im


def fit(path, size):
    return Image.open(path).convert("RGBA").resize((size, size), Image.LANCZOS)


def zoom(im, k):
    return im.resize((im.width * k, im.height * k), Image.NEAREST)


def main(out):
    section_h = 1000
    header = 190
    wm_h = 520
    W = MARGIN * 2 + COL_W * len(CONCEPTS)
    H = header + section_h * len(THEMES) + wm_h
    sheet = Image.new("RGB", (W, H), (255, 255, 255))
    d = ImageDraw.Draw(sheet)
    d.text((MARGIN, 56), "Hench: premium app icon concepts", font=font(54, 700), fill=(15, 15, 15))
    d.text((MARGIN, 128), "One Blender render per concept. iPhone uses it full-bleed; the Mac icon is "
           "the same artwork in the macOS rounded square. Sizes 180, 64 and 32 px, "
           "and 32 px magnified 3x.", font=font(24), fill=(110, 110, 115))

    y0 = header
    for theme, bg, fg, sub in THEMES:
        d.rectangle([0, y0, W, y0 + section_h], fill=bg)
        for i, (folder, title, note) in enumerate(CONCEPTS):
            base = os.path.join(HERE, folder)
            ios, mac, mark = (os.path.join(base, n) for n in ("ios-1024.png", "mac-1024.png", "mark-512.png"))
            if not os.path.exists(ios):
                continue
            x = MARGIN + i * COL_W
            y = y0 + 44
            d.text((x, y), title, font=font(32, 700), fill=fg)
            d.text((x + COL_W - 170, y + 8), theme, font=font(20), fill=sub)
            d.text((x, y + 44), note, font=font(20), fill=sub)
            y += 96
            big = ios_icon(ios, 320)
            sheet.paste(big, (x, y + 8), big)
            m = fit(mac, 336)
            sheet.paste(m, (x + 330, y), m)
            d.text((x, y + 340), "iPhone", font=font(19), fill=sub)
            d.text((x + 330 + 56, y + 340), "Mac", font=font(19), fill=sub)
            y += 400
            # iPhone sizes, then Mac sizes, bottoms aligned.
            for label, maker in (("iPhone", ios_icon), ("Mac", fit)):
                src = ios if label == "iPhone" else mac
                d.text((x, y), "%s  180 / 64 / 32 px  (32 at 3x)" % label, font=font(19), fill=sub)
                cx, base_y = x, y + 30 + 180
                for s in (180, 64, 32):
                    im = maker(src, s)
                    sheet.paste(im, (cx, base_y - s), im)
                    cx += s + 32
                z = zoom(maker(src, 32), 3)
                sheet.paste(z, (cx + 8, base_y - z.height), z)
                cx += z.width + 44
                if label == "Mac" and os.path.exists(mark):
                    mk = fit(mark, 120)
                    sheet.paste(mk, (x + COL_W - 150, base_y - 120), mk)
                    d.text((x + COL_W - 150, base_y + 6), "Mark", font=font(17), fill=sub)
                y += 240
        y0 += section_h

    # Wordmarks.
    d.rectangle([0, y0, W, H], fill=(255, 255, 255))
    d.text((MARGIN, y0 + 40), "Wordmark", font=font(32, 700), fill=(15, 15, 15))
    d.text((MARGIN + 180, y0 + 48), "SF Pro Extra Expanded, weight 760, tracking 0.32 em",
           font=font(20), fill=(120, 120, 126))
    half = (W - 2 * MARGIN - 40) // 2
    for k, name in enumerate(("wordmark-black.png", "wordmark-white.png")):
        p = os.path.join(HERE, name)
        if os.path.exists(p):
            im = Image.open(p).convert("RGB")
            im = im.resize((half, int(im.height * half / im.width)), Image.LANCZOS)
            sheet.paste(im, (MARGIN + k * (half + 40), y0 + 100))
            if k == 1:
                d.rectangle([MARGIN + half + 40, y0 + 100, MARGIN + 2 * half + 40 - 1,
                             y0 + 100 + im.height - 1], outline=(220, 220, 224))
    sheet.save(out, optimize=True)
    print("wrote", out, sheet.size)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "overview.png"))
