import sys
from PIL import Image, ImageDraw, ImageFilter

S = 4096  # draw big, downsample for clean edges
OUT = sys.argv[1]

# Background: vertical indigo gradient (opaque — iOS icons can't be transparent)
top, bot = (58, 52, 140), (24, 22, 64)
bg = Image.new("RGB", (S, S))
d = ImageDraw.Draw(bg)
for y in range(S):
    t = y / (S - 1)
    d.line([(0, y), (S, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bot)))

def u(v):  # 1024-space -> canvas
    return round(v * S / 1024)

layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ld = ImageDraw.Draw(layer)

shelf_y = 670  # top of the plank, in 1024-space
DX = 22  # shifts the books so the group is centered

# Books: (x, width, height, color)
books = [
    (262, 128, 380, (255, 140, 66)),   # orange
    (406, 112, 310, (46, 196, 182)),   # teal
]
for x, w, h, c in books:
    x += DX
    ld.rounded_rectangle([u(x), u(shelf_y - h), u(x + w), u(shelf_y)], radius=u(22), fill=c)
    # spine band: lighter tint of the book color
    band = tuple(round(ch + (255 - ch) * 0.45) for ch in c)
    ld.rounded_rectangle([u(x + 24), u(shelf_y - h + 48), u(x + w - 24), u(shelf_y - h + 70)],
                         radius=u(10), fill=band)

# Leaning yellow book, drawn separately and rotated
lw, lh = 112, 300
book = Image.new("RGBA", (u(lw), u(lh)), (0, 0, 0, 0))
bd = ImageDraw.Draw(book)
bd.rounded_rectangle([0, 0, u(lw) - 1, u(lh) - 1], radius=u(22), fill=(255, 205, 60))
bd.rounded_rectangle([u(24), u(48), u(lw - 24), u(70)], radius=u(10), fill=(255, 230, 157))
angle = 18  # counter-clockwise: top leans left onto the teal book
rot = book.rotate(angle, expand=True, resample=Image.BICUBIC)
px = u(521 + DX)  # leftmost point just touches the teal book
layer.alpha_composite(rot, (px, u(shelf_y + 7) - rot.height))  # +7: rounded corner sits on the plank

# Plank
ld = ImageDraw.Draw(layer)
ld.rounded_rectangle([u(200), u(shelf_y), u(824), u(shelf_y + 58)], radius=u(18), fill=(245, 240, 230))

# Soft shadow under everything
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
sd = ImageDraw.Draw(shadow)
sd.rounded_rectangle([u(210), u(shelf_y + 40), u(814), u(shelf_y + 90)], radius=u(25), fill=(0, 0, 0, 110))
shadow = shadow.filter(ImageFilter.GaussianBlur(u(18)))

out = bg.convert("RGBA")
out.alpha_composite(shadow)
out.alpha_composite(layer)
out = out.convert("RGB").resize((1024, 1024), Image.LANCZOS)
out.save(OUT)
out.resize((120, 120), Image.LANCZOS).save(OUT.replace(".png", "-small.png"))
