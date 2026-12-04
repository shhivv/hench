"""HENCH wordmark: caps, wide, heavy, generously tracked.

Set in SF Pro (the macOS system font, /System/Library/Fonts/SFNS.ttf) on its
variable axes: Expanded width, Bold-to-Heavy weight. Renders 4x supersampled
and downsampled, so edges are clean.

    python3 design/logo/premium/wordmark.py            # the two finals
    python3 design/logo/premium/wordmark.py --trials   # a sheet of options

Needs Pillow.
"""

import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
FONT = "/System/Library/Fonts/SFNS.ttf"
WORD = "HENCH"
NEAR_BLACK = (15, 15, 15)      # #0F0F0F
OFF_WHITE = (237, 235, 230)    # #EDEBE6

# The chosen setting.
WIDTH = 150        # SF Pro width axis: 100 normal, 125 Expanded, 150 Extra Expanded
WEIGHT = 760       # between Bold and Heavy
TRACKING = 0.32    # extra space between letters, in em
ROUND_TIGHTEN = 0.035  # optical: less space beside the C's round side, in em


def load(size, width=WIDTH, weight=WEIGHT):
    f = ImageFont.truetype(FONT, size)
    axes = f.get_variation_axes()
    values = []
    for ax in axes:
        name = ax["name"].decode() if isinstance(ax["name"], bytes) else ax["name"]
        if name == "Width":
            values.append(width)
        elif name == "Weight":
            values.append(weight)
        elif name == "Optical Size":
            values.append(ax["maximum"])  # display cut
        else:
            values.append(ax["default"])
    f.set_variation_by_axes(values)
    return f


def draw_word(size, fg, width=WIDTH, weight=WEIGHT, tracking=TRACKING, ss=4):
    """The word as an RGBA image cropped tight to the letters (supersampled)."""
    f = load(size * ss, width, weight)
    em = size * ss
    xs, x = [], 0.0
    for i, ch in enumerate(WORD):
        xs.append(x)
        adv = f.getlength(ch) + tracking * em
        nxt = WORD[i + 1] if i + 1 < len(WORD) else ""
        if ch == "C" or nxt == "C":
            adv -= ROUND_TIGHTEN * em
        x += adv
    total = x - tracking * em
    asc, desc = f.getmetrics()
    canvas = Image.new("L", (int(total + em), int(asc + desc + em)), 0)
    d = ImageDraw.Draw(canvas)
    for ch, cx in zip(WORD, xs):
        d.text((cx + em / 2, em / 2), ch, font=f, fill=255)
    box = canvas.getbbox()
    mask = canvas.crop(box)
    mask = mask.resize((max(1, mask.width // ss), max(1, mask.height // ss)), Image.LANCZOS)
    out = Image.new("RGBA", mask.size, fg + (0,))
    out.putalpha(mask)
    return out


def lockup(bg, fg, W=2400, H=800, cap=170, **kw):
    word = draw_word(int(cap / 0.705), fg, **kw)   # SF caps are ~0.705 em tall
    im = Image.new("RGB", (W, H), bg)
    im.paste(word, ((W - word.width) // 2, (H - word.height) // 2), word)
    return im


def trials(out):
    opts = [(125, 700, 0.30), (150, 600, 0.34), (150, 700, 0.34), (150, 800, 0.30),
            (150, 860, 0.26), (125, 860, 0.30)]
    rows = []
    for w, wt, tr in opts:
        im = lockup(NEAR_BLACK, OFF_WHITE, W=1800, H=300, cap=90, width=w, weight=wt, tracking=tr)
        ImageDraw.Draw(im).text((20, 12), "width %d  weight %d  tracking %.2f" % (w, wt, tr),
                                fill=(120, 120, 120), font=load(22, 100, 400))
        rows.append(im)
    sheet = Image.new("RGB", (1800, 300 * len(rows)))
    for i, r in enumerate(rows):
        sheet.paste(r, (0, 300 * i))
    sheet.save(out)
    print("wrote", out)


def main():
    if "--trials" in sys.argv:
        trials(os.path.join(HERE, "_work", "wordmark-trials.png"))
        return
    lockup(NEAR_BLACK, OFF_WHITE).save(os.path.join(HERE, "wordmark-black.png"), optimize=True)
    lockup(OFF_WHITE, NEAR_BLACK).save(os.path.join(HERE, "wordmark-white.png"), optimize=True)
    print("wrote wordmark-black.png and wordmark-white.png")


if __name__ == "__main__":
    main()
