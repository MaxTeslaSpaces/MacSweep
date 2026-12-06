"""Draws the MacSweep app icon (1024x1024 PNG). Run: python3 scripts/make_icon.py packaging/icon.png"""
import sys, math
from PIL import Image, ImageDraw, ImageFilter

S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

# macOS style rounded square with a blue to teal gradient
grad = Image.new("RGBA", (S, S))
gd = ImageDraw.Draw(grad)
for y in range(S):
    t = y / S
    r = int(40 + (20 - 40) * t); g = int(110 + (190 - 110) * t); b = int(245 + (200 - 245) * t)
    gd.line([(0, y), (S, y)], fill=(r, g, b, 255))
mask = Image.new("L", (S, S), 0)
m = 100
ImageDraw.Draw(mask).rounded_rectangle([m, m, S - m, S - m], radius=185, fill=255)
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle([m, m + 14, S - m, S - m + 14], radius=185, fill=(0, 0, 0, 90))
img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(18)))
img.paste(grad, (0, 0), mask)
d = ImageDraw.Draw(img)

# a disk ring (space map) with one highlighted slice
cx, cy, R, w = S // 2, S // 2 + 20, 250, 70
d.ellipse([cx - R, cy - R, cx + R, cy + R], outline=(255, 255, 255, 110), width=w)
d.arc([cx - R, cy - R, cx + R, cy + R], start=-90, end=40, fill=(255, 255, 255, 255), width=w)

# sparkles
def sparkle(x, y, r, a=255):
    pts = []
    for i in range(8):
        ang = math.pi / 4 * i - math.pi / 2
        rr = r if i % 2 == 0 else r * 0.28
        pts.append((x + rr * math.cos(ang), y + rr * math.sin(ang)))
    d.polygon(pts, fill=(255, 255, 255, a))

sparkle(cx, cy, 120)
sparkle(cx + 255, cy - 255, 70, 235)
sparkle(cx - 240, cy + 230, 45, 210)
img.save(sys.argv[1])
