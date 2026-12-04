"""Side by side: the gate at several sizes, as iPhone and Mac icons, large and small.

    python3 design/logo/premium/_work/gate_sizes.py
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
PREMIUM = os.path.dirname(HERE)
VARIANTS = [
    ("Now", os.path.join(PREMIUM, "concept-3")),
    ("Smaller", os.path.join(HERE, "gate-0.89")),
    ("Smaller still", os.path.join(HERE, "gate-0.80")),
    ("Smallest", os.path.join(HERE, "gate-0.71")),
]
BG = (236, 235, 232)
INK = (20, 20, 22)
MUTED = (120, 118, 114)


def font(size, bold=False):
    for path in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"]:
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


def ios_icon(path, size):
    """The full-bleed art with the iPhone's rounded corners (radius 22.37% of the side)."""
    art = Image.open(path).convert("RGB").resize((size * 4, size * 4), Image.LANCZOS)
    mask = Image.new("L", art.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, art.size[0] - 1, art.size[1] - 1], radius=int(art.size[0] * 0.2237), fill=255)
    out = Image.new("RGBA", art.size, (0, 0, 0, 0))
    out.paste(art, (0, 0), mask)
    return out.resize((size, size), Image.LANCZOS)


def mac_icon(path, size):
    return Image.open(path).convert("RGBA").resize((size, size), Image.LANCZOS)


def main():
    col, big, pad = 520, 300, 60
    width = pad * 2 + col * len(VARIANTS)
    height = 980
    sheet = Image.new("RGB", (width, height), BG)
    draw = ImageDraw.Draw(sheet)
    draw.text((pad, 34), "The gate: how big the H sits", font=font(40, True), fill=INK)
    draw.text((pad, 88), "Each as the iPhone shows it (its own rounded corners) and as the Mac shows it, then at 120, 60 and 29 px.",
              font=font(22), fill=MUTED)
    for i, (label, folder) in enumerate(VARIANTS):
        x = pad + i * col
        ios, mac = os.path.join(folder, "ios-1024.png"), os.path.join(folder, "mac-1024.png")
        if not os.path.exists(ios):
            continue
        draw.text((x, 150), label, font=font(28, True), fill=INK)
        sheet.paste(ios_icon(ios, big), (x, 200), ios_icon(ios, big))
        draw.text((x, 510), "iPhone", font=font(20), fill=MUTED)
        m = mac_icon(mac, big + 40)
        sheet.paste(m, (x - 20, 540), m)
        draw.text((x, 880), "Mac", font=font(20), fill=MUTED)
        sx = x + big + 30
        y = 200
        for s in (120, 60, 29):
            icon = ios_icon(ios, s)
            sheet.paste(icon, (sx, y), icon)
            y += s + 24
        y = 600
        for s in (120, 64, 32):
            icon = mac_icon(mac, s)
            sheet.paste(icon, (sx, y), icon)
            y += s + 16
    out = os.path.join(HERE, "gate-sizes.png")
    sheet.save(out)
    print(out)


if __name__ == "__main__":
    sys.exit(main())
