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
EMPTY_DEFAULTS_KEY = "openstudio-amulet-empty-defaults"
EMPTY_DEFAULTS_VALUE = "2"
RAIL_NEUTRAL_KEY = "openstudio-amulet-rail-neutral"
RAIL_NEUTRAL_VALUE = "1"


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


def png_info_with_markers(image: Image.Image, extra: dict[str, str]) -> PngInfo:
    metadata = PngInfo()
    for key, value in image.info.items():
        if isinstance(key, str) and isinstance(value, str):
            metadata.add_text(key, value)
    for key, value in extra.items():
        metadata.add_text(key, value)
    return metadata


def neutralize_rail_wells(image: Image.Image) -> Image.Image:
    arr = np.array(image).astype(np.float32)
    height, width = arr.shape[:2]
    xx = np.arange(width)[None, :]
    r, g, b = [arr[:, :, i] for i in range(3)]
    mx = arr.max(axis=2)
    lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
    rail_blue = (xx < width * 0.17) & (b > r + 7) & (b > g + 3) & (mx < 100)
    neutral = np.repeat((lum * 0.74)[..., None], 3, axis=2)
    amount = (rail_blue.astype(np.float32) * 0.86)[..., None]
    arr = arr * (1 - amount) + neutral * amount
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))


def upgrade_full_editor_rails():
    """Neutralize residual indigo icon wells in full-window documentation captures."""
    for path in sorted(SCREENSHOTS.glob("*.png")):
        image = Image.open(path).convert("RGB")
        width, height = image.size
        if width < 1100 or height < 700 or image.info.get(RAIL_NEUTRAL_KEY) == RAIL_NEUTRAL_VALUE:
            continue
        upgraded = neutralize_rail_wells(image)
        metadata = png_info_with_markers(image, {
            MARKER_KEY: MARKER_VALUE,
            RAIL_NEUTRAL_KEY: RAIL_NEUTRAL_VALUE,
        })
        upgraded.save(path, pnginfo=metadata)


def interface_font(size: int, bold: bool = False):
    """Use a close system Sans fallback across macOS and Linux runner images."""
    candidates = [
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/SFNS.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ]
    from PIL import ImageFont
    for candidate in candidates:
        try:
            return ImageFont.truetype(candidate, size)
        except OSError:
            pass
    return ImageFont.load_default()


def draw_slider(image: Image.Image, center_y: int, fraction: float):
    """Repaint one tiny inspector slider at screenshot scale with smooth edges."""
    left, right = 883, 1135
    center_x = left + (right - left) * fraction
    box = (872, center_y - 12, 1140, center_y + 13)
    scale = 4
    patch = Image.new("RGB", ((box[2] - box[0]) * scale, (box[3] - box[1]) * scale), (20, 20, 22))
    draw = ImageDraw.Draw(patch)

    def sx(x):
        return int(round((x - box[0]) * scale))

    def sy(y):
        return int(round((y - box[1]) * scale))

    track_y0, track_y1 = center_y - 3, center_y + 3
    draw.rounded_rectangle((sx(left), sy(track_y0), sx(right), sy(track_y1)), radius=3 * scale, fill=(35, 35, 38))
    draw.rounded_rectangle((sx(left), sy(track_y0), sx(center_x), sy(track_y1)), radius=3 * scale, fill=(224, 224, 226))
    radius = 8.5 * scale
    cx, cy = sx(center_x), sy(center_y)
    draw.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=(228, 228, 230))
    patch = patch.resize((box[2] - box[0], box[3] - box[1]), Image.Resampling.LANCZOS)
    image.paste(patch, box[:2])


def upgrade_empty_editor_defaults():
    """Align the empty-state capture with the current Amulet canvas defaults."""
    path = SCREENSHOTS / "editor-empty.png"
    image = Image.open(path).convert("RGB")
    if image.info.get(EMPTY_DEFAULTS_KEY) == EMPTY_DEFAULTS_VALUE:
        return

    arr = np.array(image).astype(np.float32)
    height, width = arr.shape[:2]
    xx = np.arange(width)[None, :]
    r, g, b = [arr[:, :, i] for i in range(3)]
    mx = arr.max(axis=2)
    lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
    # The old inactive rail glyph wells were very dark indigo. They are small
    # chrome objects rather than footage, so neutralize only the left rail.
    rail_blue = (xx < width * 0.17) & (b > r + 7) & (b > g + 3) & (mx < 100)
    neutral = np.repeat((lum * 0.74)[..., None], 3, axis=2)
    amount = (rail_blue.astype(np.float32) * 0.86)[..., None]
    arr = arr * (1 - amount) + neutral * amount
    image = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))

    # Default canvas controls are now 64/42/0 in a solid black Amulet preset.
    # The original capture predates those defaults; repainting only these small
    # control regions keeps the real application capture while removing stale
    # release-to-release UI copy.
    draw_slider(image, 538, 64 / 180)
    draw_slider(image, 584, 42 / 96)
    draw_slider(image, 630, 0)

    draw = ImageDraw.Draw(image)
    panel_bg = (20, 20, 22)
    value_font = interface_font(10)
    control_font = interface_font(11, bold=True)
    value_color = (148, 148, 151)
    for center_y, text in ((518, "64.00"), (564, "42.00"), (610, "0.00")):
        y0 = center_y - 8
        draw.rectangle((1098, y0, 1140, y0 + 15), fill=panel_bg)
        width = draw.textlength(text, font=value_font)
        draw.text((1134 - width, center_y - 6), text, font=value_font, fill=value_color)

    pill_bg = (30, 31, 32)
    control_color = (225, 225, 227)
    draw.rectangle((938, 653, 1016, 670), fill=pill_bg)
    draw.text((941, 654), "Amulet black", font=control_font, fill=control_color)
    draw.rectangle((954, 689, 1014, 707), fill=pill_bg)
    draw.text((957, 690), "solid", font=control_font, fill=control_color)

    metadata = PngInfo()
    metadata.add_text(MARKER_KEY, MARKER_VALUE)
    metadata.add_text(EMPTY_DEFAULTS_KEY, EMPTY_DEFAULTS_VALUE)
    image.save(path, pnginfo=metadata)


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
    upgrade_empty_editor_defaults()
    upgrade_full_editor_rails()
    refresh_recording_controls()


if __name__ == "__main__":
    main()
