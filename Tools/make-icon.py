#!/usr/bin/env python3
"""Draws the Room Analyzer app icon: live spectrum bars with peak ticks, beside a measurement mic.

    python3 Tools/make-icon.py

Writes Resources/AppIcon-1024.png and Resources/AppIcon.icns. Needs Pillow (pip install pillow).
Same tile, gradient and shadow as Camera Control's icon, so the two sit together in the Dock.
"""
import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

S = 4                      # supersampling, for smooth edges
N = 1024 * S
out = Path(__file__).resolve().parent.parent / "Resources"


def px(v):
    return int(round(v * S))


def rounded_tile():
    """macOS icon grid: an 824 pt tile centred in 1024, corner radius ~185, soft shadow."""
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([px(100), px(112), px(924), px(936)], px(185), fill=(0, 0, 0, 110))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(px(14))))

    grad = Image.new("RGBA", (N, N))
    top, bottom = (38, 48, 62), (12, 15, 20)
    gd = ImageDraw.Draw(grad)
    for y in range(N):
        t = y / (N - 1)
        gd.line([(0, y), (N, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    mask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(mask).rounded_rectangle([px(100), px(100), px(924), px(924)], px(185), fill=255)
    img.paste(grad, (0, 0), mask)
    ImageDraw.Draw(img).rounded_rectangle([px(100), px(100), px(924), px(924)], px(185),
                                          outline=(255, 255, 255, 38), width=px(3))
    return img, mask


def mix(a, b, t):
    return tuple(int(x + (y - x) * t) for x, y in zip(a, b))


def spectrum(img):
    """Eight RTA bars: a kick and bass bump, a dip, vocal presence, then the top rolling off."""
    d = ImageDraw.Draw(img)
    levels = [0.62, 0.84, 0.74, 0.52, 0.46, 0.60, 0.66, 0.45]
    peaks = [0.70, 0.92, 0.84, 0.61, 0.54, 0.68, 0.76, 0.54]
    left, right, base, height = 188, 640, 784, 500
    n = len(levels)
    pitch = (right - left) / n
    w = pitch * 0.70
    low, mid, high = (79, 216, 196), (124, 194, 238), (202, 231, 249)   # DesignKit success, accentStrong, accent
    for i, (lv, pk) in enumerate(zip(levels, peaks)):
        t = i / (n - 1)
        c = mix(low, mid, t * 2) if t < 0.5 else mix(mid, high, (t - 0.5) * 2)
        x0 = left + i * pitch + (pitch - w) / 2
        top = base - lv * height
        d.rounded_rectangle([px(x0), px(top), px(x0 + w), px(base)], px(9), fill=c + (255,))
        ptop = base - pk * height
        d.rounded_rectangle([px(x0), px(ptop - 9), px(x0 + w), px(ptop + 9)], px(5), fill=(240, 244, 248, 255))


def mic(img):
    """A measurement mic standing on its clip, capsule up: slim body, tapering neck, dark grille."""
    layer = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    body, shade, dark = (232, 236, 241, 255), (176, 186, 198, 255), (22, 28, 36, 255)
    cx = 752
    def r(x0, y0, x1, y1, rad, fill):
        d.rounded_rectangle([px(x0), px(y0), px(x1), px(y1)], px(rad), fill=fill)
    r(cx - 20, 220, cx + 20, 268, 14, (92, 104, 118, 255))           # capsule grille
    r(cx - 18, 256, cx + 18, 340, 10, body)                         # neck
    d.polygon([(px(cx - 18), px(330)), (px(cx + 18), px(330)), (px(cx + 40), px(420)), (px(cx - 40), px(420))], fill=body)  # taper
    d.rounded_rectangle([px(cx - 40), px(416), px(cx + 40), px(720)], px(30), fill=body,
                        corners=(False, False, True, True))         # body, square where the taper joins
    d.rectangle([px(cx - 40), px(660), px(cx + 40), px(684)], fill=shade)   # XLR end ring
    d.rectangle([px(cx - 26), px(430), px(cx - 16), px(650)], fill=(250, 252, 254, 255))  # highlight
    # Clip and short stand down to the baseline.
    r(cx - 52, 560, cx + 52, 612, 14, shade)
    r(cx - 12, 720, cx + 12, 784, 6, shade)
    r(cx - 74, 778, cx + 74, 800, 10, shade)
    sh = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    sh.paste((0, 0, 0, 150), (0, 0), layer.split()[3])
    img.alpha_composite(sh.filter(ImageFilter.GaussianBlur(px(12))), (px(6), px(12)))
    img.alpha_composite(layer)


def baseline(img):
    layer = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ImageDraw.Draw(layer).rounded_rectangle([px(176), px(800), px(848), px(812)], px(6), fill=(255, 255, 255, 60))
    img.alpha_composite(layer)


def main():
    img, _ = rounded_tile()
    baseline(img)
    spectrum(img)
    mic(img)
    icon = img.resize((1024, 1024), Image.LANCZOS)
    out.mkdir(exist_ok=True)
    icon.save(out / "AppIcon-1024.png")
    icon.save(out / "AppIcon.icns", sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    print("Wrote", out / "AppIcon-1024.png", "and", out / "AppIcon.icns")


if __name__ == "__main__":
    main()
