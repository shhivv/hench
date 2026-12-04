"""The gate's styles side by side, as iPhone icons, large and at 60 and 29 px.

    python3 design/logo/premium/_work/styles_sheet.py
"""
import os

from PIL import Image, ImageDraw

from gate_sizes import BG, INK, MUTED, font, ios_icon

HERE = os.path.dirname(os.path.abspath(__file__))
STYLES = [
    ("A  Black ceramic", "gate-0.80", "What you liked, smaller"),
    ("B  Chrome", "style-chrome", "Mirror-polished steel"),
    ("C  Champagne", "style-champagne", "Brushed champagne gold"),
    ("D  Ivory", "style-ivory", "Glossy white ceramic"),
    ("E  Bone", "style-bone", "Black gate on a light tile"),
    ("F  Backlit", "style-backlit", "Warm light from underneath"),
    ("G  Inlaid", "style-inlaid", "Cut into the tile, lined in gold"),
]


def main():
    cols, col_w, row_h, big, pad = 4, 480, 470, 300, 60
    rows = (len(STYLES) + cols - 1) // cols
    sheet = Image.new("RGB", (pad * 2 + cols * col_w, 150 + rows * row_h), BG)
    draw = ImageDraw.Draw(sheet)
    draw.text((pad, 34), "The gate, in other styles", font=font(40, True), fill=INK)
    draw.text((pad, 88), "Same shape and size. As the iPhone shows it, then at 60 and 29 px.", font=font(22), fill=MUTED)
    for i, (label, folder, note) in enumerate(STYLES):
        x, y = pad + (i % cols) * col_w, 150 + (i // cols) * row_h
        path = os.path.join(HERE, folder, "ios-1024.png")
        draw.text((x, y), label, font=font(26, True), fill=INK)
        draw.text((x, y + 36), note, font=font(19), fill=MUTED)
        icon = ios_icon(path, big)
        sheet.paste(icon, (x, y + 76), icon)
        sy = y + 76
        for s in (60, 29):
            small = ios_icon(path, s)
            sheet.paste(small, (x + big + 24, sy), small)
            sy += s + 20
    out = os.path.join(HERE, "gate-styles.png")
    sheet.save(out)
    print(out)


if __name__ == "__main__":
    main()
