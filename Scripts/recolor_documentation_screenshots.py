#!/usr/bin/env python3
"""Refresh documentation captures for the Amulet black interface.

The source captures were made in the real application with real Big Buck Bunny
footage. This script is intentionally a color/compose pass, not a fake UI
renderer: it preserves the original layout, footage, text and control geometry,
while mapping the former indigo accent treatment to the current white-on-black
design system. Keeping the transformation in code makes future screenshot
refreshes repeatable instead of relying on one-off image editor state. Written
PNG metadata marks completed files, so rerunning the utility cannot gradually
double-darken the published captures.
"""

from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from PIL.PngImagePlugin import PngInfo

ROOT = Path(__file__).resolve().parents[1]
SCREENSHOTS = ROOT / "assets" / "screenshots"
MARKER_KEY = "openstudio-amulet-recolor"
MARKER_VALUE = "1"


def already_recolored(image: Image.Image) -> bool:
    return image.info.get(MARKER_KEY) == MARKER_VALUE


def save_recolored(image: Image.Image, path: Path):
    metadata = PngInfo()
    metadata.add_text(MARKER_KEY, MARKER_VALUE)
    image.save(path, pnginfo=metadata)


# Full-editor captures share the same broad chrome geometry. Restricting the
# chrome recolor to these areas protects the real footage in the preview.
def chrome_region_mask(shape):
    height, width = shape[:2]
    yy, xx = np.mgrid[0:height, 0:width]
    return (
        (xx < width * 0.17)
        | (xx > width * 0.725)
        | (yy < height * 0.115)
        | (yy > height * 0.68)
    )


def label_components(mask):
    """Small 4-connected-component labeler; keeps this utility dependency-light."""
    labels = np.zeros(mask.shape, dtype=np.int32)
    objects = []
    height, width = mask.shape
    next_label = 0
    for start_y, start_x in zip(*np.nonzero(mask)):
        start_y = int(start_y)
        start_x = int(start_x)
        if labels[start_y, start_x]:
            continue
        next_label += 1
        min_x = max_x = start_x
        min_y = max_y = start_y
        stack = [(start_y, start_x)]
        labels[start_y, start_x] = next_label
        while stack:
            y, x = stack.pop()
            min_x = min(min_x, x)
            max_x = max(max_x, x)
            min_y = min(min_y, y)
            max_y = max(max_y, y)
            for ny, nx in ((y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)):
                if 0 <= ny < height and 0 <= nx < width and mask[ny, nx] and not labels[ny, nx]:
                    labels[ny, nx] = next_label
                    stack.append((ny, nx))
        objects.append((slice(min_y, max_y + 1), slice(min_x, max_x + 1)))
    return labels, objects


def recolor_chrome(path: Path, output: Path, full_chrome: bool = False, mark: bool = True):
    image = Image.open(path).convert("RGB")
    if already_recolored(image):
        return
    original = np.array(image).astype(np.float32)
    arr = original.copy()
    height, width = arr.shape[:2]
    region = np.ones((height, width), dtype=bool) if full_chrome else chrome_region_mask(arr.shape)

    r, g, b = [original[:, :, i] for i in range(3)]
    mx = original.max(axis=2)
    mn = original.min(axis=2)
    spread = mx - mn
    lum = 0.2126 * r + 0.7152 * g + 0.0722 * b

    # Remove the residual blue cast from dark panels. The compression is mild:
    # separators and control elevation survive, but the chrome reads as black.
    neutral_dark = (spread < 14) & (mx < 105) & region
    depth = np.clip((105 - mx) / 105, 0, 1) * 0.55 + 0.38
    target = lum * depth
    neutral = np.stack([target, target, target + 1.5], axis=2)
    alpha = np.where(neutral_dark, 0.9, 0.0)[..., None]
    arr = arr * (1 - alpha) + neutral * alpha

    # Detect solid accent buttons before recoloring. Their white labels need to
    # become black after the fill becomes white; icons/sliders do not need this.
    blue = (
        (b > 80)
        & (r < b * 0.66)
        & (g < b * 0.78)
        & ((b - r) > 34)
        & region
    )
    labels, objects = label_components(blue)
    invert_regions = []
    for index, sli in enumerate(objects, 1):
        if sli is None:
            continue
        ys, xs = sli
        w = xs.stop - xs.start
        h = ys.stop - ys.start
        component = labels[sli] == index
        area = int(component.sum())
        fill = area / max(1, w * h)
        solid_button = (45 <= w <= 290 and 17 <= h <= 38 and fill > 0.42)
        solid_check = 10 <= w <= 34 and 10 <= h <= 34 and fill > 0.48
        if solid_button or solid_check:
            invert_regions.append((xs.start, ys.start, xs.stop, ys.stop))

    strength = np.clip((b - r) / 110, 0, 1) * np.clip((b - g + 25) / 70, 0, 1)
    whiteness = np.clip(165 + (b - 80) * 0.38, 165, 255)
    white_target = np.repeat(whiteness[..., None], 3, axis=2)
    amount = (blue.astype(np.float32) * strength * 0.96)[..., None]
    arr = arr * (1 - amount) + white_target * amount

    # Invert only antialiased light glyphs inside detected solid buttons.
    original_lum = lum
    original_spread = spread
    glyph = (original_lum > 115) & (original_spread < 90)
    black = np.array([8, 8, 8], dtype=np.float32)
    for x0, y0, x1, y1 in invert_regions:
        pad = 2
        x0 = max(0, x0 - pad)
        y0 = max(0, y0 - pad)
        x1 = min(width, x1 + pad)
        y1 = min(height, y1 + pad)
        region_glyph = glyph[y0:y1, x0:x1]
        weight = np.clip((original_lum[y0:y1, x0:x1] - 105) / 145, 0, 1) * region_glyph.astype(np.float32)
        arr[y0:y1, x0:x1] = arr[y0:y1, x0:x1] * (1 - weight[..., None]) + black * weight[..., None]

    # Orange zoom/QA pills become neutral light gray. Component size constraints
    # prevent animal fur and other real footage colors from being affected.
    orange = (r > 170) & (g > 55) & (g < 190) & (b < 125) & (r > g * 1.25) & region
    labels, objects = label_components(orange)
    orange_mask = np.zeros_like(orange)
    for index, sli in enumerate(objects, 1):
        if sli is None:
            continue
        ys, xs = sli
        w = xs.stop - xs.start
        h = ys.stop - ys.start
        component = labels[sli] == index
        area = int(component.sum())
        if area > 18 and ((w >= 12 and h <= 28 and area < 5000) or (w <= 10 and h >= 20 and area < 2000) or area < 180):
            orange_mask[sli][component] = True
    if orange_mask.any():
        orange_value = np.clip((r + g) / 2 + 30, 110, 225)
        orange_target = np.repeat(orange_value[..., None], 3, axis=2)
        amount = (orange_mask.astype(np.float32) * 0.82)[..., None]
        arr = arr * (1 - amount) + orange_target * amount

    # Snap guides are narrow vertical yellow lines rather than horizontal pill
    # accents. Treat them separately so macOS traffic-light buttons and warm
    # colors in real footage remain untouched.
    yellow = (r > 145) & (g > 95) & (b < 140) & (r > g * 1.03) & (g > b * 1.5) & region
    labels, objects = label_components(yellow)
    yellow_mask = np.zeros_like(yellow)
    for index, sli in enumerate(objects, 1):
        if sli is None:
            continue
        ys, xs = sli
        w = xs.stop - xs.start
        h = ys.stop - ys.start
        component = labels[sli] == index
        area = int(component.sum())
        if w <= 12 and h >= 24 and area < 2500:
            yellow_mask[sli][component] = True
    if yellow_mask.any():
        amount = (yellow_mask.astype(np.float32) * 0.95)[..., None]
        arr = arr * (1 - amount) + np.array([235, 235, 235], dtype=np.float32) * amount

    result = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))
    if mark:
        save_recolored(result, output)
    else:
        result.save(output)


def finish_empty_editor():
    """Remove the obsolete radial preview glow and desktop-edge leakage."""
    path = SCREENSHOTS / "editor-empty.png"
    image = Image.open(path).convert("RGB")
    if already_recolored(image):
        return
    arr = np.array(image)
    # Force the obsolete radial preview backdrop to true black while preserving
    # the elevated empty-state card. Coordinates are in the original 1180px-wide
    # capture, not the scaled README rendering.
    preview = (slice(72, 585), slice(208, 881))
    region = arr[preview].copy()
    yy, xx = np.mgrid[72:585, 208:881]
    inside_card = (xx >= 288) & (xx <= 785) & (yy >= 160) & (yy <= 480)
    region[~inside_card] = np.minimum(region[~inside_card], 5)
    arr[preview] = region
    image = Image.fromarray(arr)
    # The original capture included a few desktop pixels beside the rounded
    # macOS window. Cropping those columns keeps the black presentation clean.
    save_recolored(image.crop((9, 0, 1171, image.height)), path)


def refresh_recording_controls():
    """Put the floating HUD over darkened real footage instead of a blue desktop."""
    path = SCREENSHOTS / "recording-draw-controls.png"
    source = Image.open(path).convert("RGB")
    if already_recolored(source):
        return
    recolored_path = Path("/tmp/recording-hud-recolored.png")
    recolor_chrome(path, recolored_path, full_chrome=True)
    hud_image = Image.open(recolored_path).convert("RGB")

    # Use the real open footage already shipped with the repository, darkened as
    # a capture-time desktop backdrop. The HUD geometry itself still comes from
    # the original application capture.
    footage = Image.open(ROOT / "assets" / "renders" / "composition-frame.png").convert("RGB")
    inner = footage.crop((72, 72, 711, 430)).resize(source.size, Image.Resampling.LANCZOS)
    inner = inner.filter(ImageFilter.GaussianBlur(1.2))
    backdrop = Image.eval(inner, lambda channel: int(channel * 0.30))

    # Original HUD bounds in the 560×120 capture. A rounded mask removes the
    # former desktop color from antialiased corners without redrawing the HUD.
    box = (89, 17, 449, 101)
    hud = hud_image.crop(box)
    mask = Image.new("L", hud.size, 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle((0, 0, hud.width - 1, hud.height - 1), radius=32, fill=255)
    backdrop.paste(hud, box[:2], mask)
    save_recolored(backdrop, path)


def main():
    captures = sorted(SCREENSHOTS.glob("*.png"))
    for path in captures:
        # Preset/backdrop proof images intentionally document colorful output
        # rendering rather than editor chrome. Leave their pixels untouched.
        if path.name in {"neon-backdrop.png", "window-capture-frame.png", "clip-transition-flash.png", "cursor-halo-preview.png"}:
            continue
        needs_postprocess = path.name in {"editor-empty.png", "recording-draw-controls.png"}
        recolor_chrome(path, path, full_chrome=needs_postprocess, mark=not needs_postprocess)
    finish_empty_editor()
    refresh_recording_controls()


if __name__ == "__main__":
    main()
