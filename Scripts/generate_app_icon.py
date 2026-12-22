#!/usr/bin/env python3
"""Generate the monochrome OpenStudio app icon and PNG-backed ICNS resources."""
from PIL import Image, ImageDraw
from pathlib import Path
import struct

def draw_icon(size):
    scale = size / 1024
    im = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    d=ImageDraw.Draw(im)
    # macOS-style full-bleed dark squircle approximation.
    inset = int(100 * scale)
    radius = int(215 * scale)
    d.rounded_rectangle((inset, inset, size - inset, size - inset), radius=radius, fill=(5, 5, 8, 255))
    # Subtle raised inner bezel, still monochrome. Build it from two filled
    # squircles rather than a stroked rounded rectangle: Pillow's stroke joins
    # can leave one-pixel gaps at large corner radii, which reads as a broken
    # icon outline at Dock size.
    inset2 = int(114 * scale)
    bezel_width = max(1, int(5 * scale))
    d.rounded_rectangle((inset2, inset2, size - inset2, size - inset2), radius=int(198 * scale), fill=(255, 255, 255, 22))
    inner = inset2 + bezel_width
    d.rounded_rectangle((inner, inner, size - inner, size - inner), radius=max(1, int(198 * scale) - bezel_width), fill=(5, 5, 8, 255))
    # White film frame.
    x0 = int(285 * scale)
    y0 = int(380 * scale)
    x1 = int(739 * scale)
    y1 = int(644 * scale)
    d.rounded_rectangle((x0, y0, x1, y1), radius=int(52 * scale), fill=(246, 246, 246, 255))
    # Film perforations.
    hole_w = int(34 * scale)
    hole_h = int(42 * scale)
    for yy in (int(410 * scale), int(572 * scale)):
        for xx in (int(318 * scale), int(672 * scale)):
            d.rounded_rectangle((xx, yy, xx + hole_w, yy + hole_h), radius=int(9 * scale), fill=(5, 5, 8, 255))
    # Center black play triangle.
    cx = int(512 * scale)
    cy = int(512 * scale)
    aw = int(86 * scale)
    ah = int(108 * scale)
    d.polygon([(cx - aw // 2, cy - ah // 2), (cx - aw // 2, cy + ah // 2), (cx + aw // 2, cy)], fill=(5, 5, 8, 255))
    return im

root = Path(__file__).resolve().parents[1]
master = draw_icon(1024)
(root / 'assets/app-icon-source.png').parent.mkdir(exist_ok=True)
master.save(root / 'assets/app-icon-source.png')
entries = []
for tag, size in [(b'ic07',128),(b'ic08',256),(b'ic09',512),(b'ic10',1024)]:
    img=master if size==1024 else draw_icon(size)
    import io
    buf = io.BytesIO()
    img.save(buf, format='PNG')
    data = buf.getvalue()
    entries.append(tag + struct.pack('>I', len(data) + 8) + data)
icns = b'icns' + struct.pack('>I', 8 + sum(len(x) for x in entries)) + b''.join(entries)
(root / 'Resources/AppIcon.icns').write_bytes(icns)
print('wrote', len(icns), 'bytes')
