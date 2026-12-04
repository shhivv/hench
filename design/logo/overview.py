"""Contact sheet for the Hench icon concepts.

Shows every concept large and at 180, 64 and 32 px, as an iPhone icon
(iOS-style rounded mask) and as a Mac icon (with its own squircle and
margin, as in the Dock), plus the standalone mark, on light and on dark.

    python3 design/logo/overview.py [output.png]

Needs Pillow. Reads concept-N/{ios-1024,mac-1024,mark-512}.png.
"""

import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
CONCEPTS = [
    ("concept-1", "1  Helping hand"),
    ("concept-2", "2  The sidekick"),
    ("concept-3", "3  Smiling H"),
]
THEMES = [
    ("Light", (242, 242, 247), (28, 28, 30), (110, 110, 115)),
    ("Dark", (24, 24, 27), (245, 245, 247), (150, 150, 158)),
]
COL_W = 820
MARGIN = 70
SS = 4  # supersampling for the iOS mask


def font(size, bold=False):
    for path in ("/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"):
        try:
            f = ImageFont.truetype(path, size)
            if bold:
                try:
                    f.set_variation_by_name("Semibold")
                except Exception:
                    pass
            return f
        except OSError:
            continue
    return ImageFont.load_default()


def squircle(size, n=5.0):
    """Anti-aliased superellipse mask, like the iOS home-screen icon shape."""
    big = size * SS
    m = Image.new("L", (big, big), 0)
    px = m.load()
    h = big / 2.0
    for y in range(big):
        v = abs((y + 0.5) - h) / h
        vn = v ** n
        if vn > 1:
            continue
        # half-width of the row where |u|^n + |v|^n <= 1
        u = (1 - vn) ** (1.0 / n)
        x0 = int(round(h - u * h))
        x1 = int(round(h + u * h))
        for x in range(x0, x1):
            px[x, y] = 255
    return m.resize((size, size), Image.LANCZOS)


_MASK = None


def ios_icon(path, size):
    """The full-bleed iOS render as the home screen shows it (rounded)."""
    global _MASK
    im = Image.open(path).convert("RGB")
    if _MASK is None or _MASK.size != im.size:
        _MASK = squircle(im.size[0])
    rgba = im.convert("RGBA")
    rgba.putalpha(_MASK)
    return rgba.resize((size, size), Image.LANCZOS)


def fit(path, size):
    return Image.open(path).convert("RGBA").resize((size, size), Image.LANCZOS)


def main(out):
    rows_h = 64 + 300 + 34 + 30 + 180 + 34 + 30 + 180 + 40
    header = 150
    W = MARGIN * 2 + COL_W * len(CONCEPTS)
    H = header + rows_h * len(THEMES) + 30
    sheet = Image.new("RGB", (W, H), (255, 255, 255))
    d = ImageDraw.Draw(sheet)
    d.text((MARGIN, 52), "Hench: app icon concepts", font=font(46, True), fill=(20, 20, 22))
    d.text((MARGIN, 108), "Each column: iPhone and Mac icons at full size, then 180, 64 and 32 px, "
           "plus the standalone mark. Rendered in Blender (Cycles).",
           font=font(22), fill=(110, 110, 115))

    y0 = header
    for theme, bg, fg, sub in THEMES:
        d.rectangle([0, y0, W, y0 + rows_h], fill=bg)
        for i, (folder, title) in enumerate(CONCEPTS):
            base = os.path.join(HERE, folder)
            x = MARGIN + i * COL_W
            y = y0 + 30
            d.text((x, y), title, font=font(30, True), fill=fg)
            d.text((x + COL_W - 150, y + 6), theme, font=font(20), fill=sub)
            y += 54
            ios = os.path.join(base, "ios-1024.png")
            mac = os.path.join(base, "mac-1024.png")
            mark = os.path.join(base, "mark-512.png")
            # Row 1: large iPhone, large Mac, mark
            if os.path.exists(ios):
                sheet.paste(ios_icon(ios, 280), (x, y + 10), ios_icon(ios, 280))
            if os.path.exists(mac):
                im = fit(mac, 300)
                sheet.paste(im, (x + 290, y), im)
            if os.path.exists(mark):
                im = fit(mark, 190)
                sheet.paste(im, (x + 610, y + 55), im)
            d.text((x, y + 304), "iPhone", font=font(18), fill=sub)
            d.text((x + 290 + 40, y + 304), "Mac", font=font(18), fill=sub)
            d.text((x + 610, y + 304), "Mark", font=font(18), fill=sub)
            y += 300 + 34 + 30
            # Row 2: iPhone sizes
            d.text((x, y - 28), "iPhone  180 / 64 / 32 px", font=font(18), fill=sub)
            if os.path.exists(ios):
                cx = x
                for s in (180, 64, 32):
                    im = ios_icon(ios, s)
                    sheet.paste(im, (cx, y + 180 - s), im)
                    cx += s + 40
            y += 180 + 34 + 30
            # Row 3: Mac sizes (canvas includes Apple's margin, as in the Dock)
            d.text((x, y - 28), "Mac  180 / 64 / 32 px", font=font(18), fill=sub)
            if os.path.exists(mac):
                cx = x
                for s in (180, 64, 32):
                    im = fit(mac, s)
                    sheet.paste(im, (cx, y + 180 - s), im)
                    cx += s + 40
            # Marks small, to the right of the size rows
            if os.path.exists(mark):
                cx = x + 470
                for s in (128, 64, 32):
                    im = fit(mark, s)
                    sheet.paste(im, (cx, y + 180 - s), im)
                    cx += s + 30
                d.text((x + 470, y - 28), "Mark  128 / 64 / 32 px", font=font(18), fill=sub)
        y0 += rows_h
    sheet.save(out, optimize=True)
    print("wrote", out, sheet.size)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "overview.png"))
