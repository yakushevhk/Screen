#!/usr/bin/env python3
"""Promote verified native UI-probe captures into documentation screenshots."""
import sys
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]


def crop_window(path):
    image = Image.open(path).convert("RGB")
    scan = image
    # Context-menu evidence is intentionally a full-screen capture because the
    # menu is a separate AppKit window. Blank the macOS menu bar and Dock before
    # thresholding; otherwise their bright pixels expand the crop beyond the
    # black desktop surrounding the application. The context menu itself can
    # legitimately extend below the editor window, so only the actual bar/Dock
    # bands are removed.
    if image.width >= 1800 and image.height >= 1000:
        scan = image.copy()
        pixels = scan.load()
        for y in range(0, 30):
            for x in range(image.width):
                pixels[x, y] = (0, 0, 0)
        for y in range(max(0, image.height - 95), image.height):
            for x in range(image.width):
                pixels[x, y] = (0, 0, 0)
    # Pillow runs the threshold/bounding-box scan in C. A per-pixel Python scan
    # is needlessly slow for the several full-screen captures promoted here.
    mask = scan.convert("L").point(lambda value: 255 if value > 10 else 0)
    bbox = mask.getbbox()
    if not bbox:
        raise ValueError(f"could not find application window in {path}")
    return image.crop(bbox)


def crop_recording_controls(path):
    image = Image.open(path).convert("RGB")
    # The capture HUD is a separate floating NSPanel centered just below the
    # macOS menu bar. A window crop cannot contain it, and a whole-app crop
    # would make the compact drawing controls illegible in documentation.
    left = max(0, int(image.width * 0.36))
    right = min(image.width, int(image.width * 0.64))
    top = 26 if image.height > 500 else 0
    bottom = min(image.height, top + int(image.height * 0.195))
    return image.crop((left, top, right, bottom))


def main():
    artifact_dir = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/tmp/openstudio-ui-probe")
    output_dir = ROOT / "assets" / "screenshots"
    output_dir.mkdir(parents=True, exist_ok=True)
    mapping = {
        "probe-main-external.png": ["editor-main.png"],
        "probe-after-clicks-external.png": ["release-canvas-regression.png"],
        "probe-empty-external.png": ["editor-empty.png"],
        "probe-compact-external.png": ["editor-compact.png"],
        "probe-medium-external.png": ["editor-medium.png"],
        "probe-timeline-context-menu-external.png": ["timeline-context-menu.png"],
        "probe-timeline-overlay-drag-external.png": ["timeline-overlay-lanes.png"],
        "probe-timeline-reorder-external.png": ["timeline-drag-reorder.png"],
        "probe-timeline-magnification-external.png": ["timeline-magnification.png"],
        "probe-save-overwrite-external.png": ["save-overwrite.png"],
        "probe-export-complete-external.png": ["release-export-complete.png"],
        "probe-recording-active-external.png": ["recording-draw-controls.png"],
        "probe-inspector-cursor-external.png": ["cursor-emphasis-controls.png"],
        "probe-inspector-click-effects-external.png": ["click-effects-ui.png"],
        "probe-inspector-click-sounds-external.png": ["click-sound-controls.png"],
        "probe-inspector-title-external.png": ["title-card-controls.png"],
        "probe-inspector-annotations-external.png": ["annotation-controls.png"],
        "probe-inspector-audio-external.png": ["audio-mastering-controls.png"],
        "probe-inspector-bottom-external.png": ["export-share-controls.png"],
        "probe-export-webm-controls-external.png": ["export-webm-apng-controls.png"],
    }
    written = []
    missing = []
    for source_name, destinations in mapping.items():
        source = artifact_dir / source_name
        if not source.exists():
            missing.append(source_name)
            continue
        cropped = crop_recording_controls(source) if source_name == "probe-recording-active-external.png" else crop_window(source)
        for destination in destinations:
            target = output_dir / destination
            cropped.save(target)
            written.append(destination)
        if source_name == "probe-timeline-overlay-drag-external.png":
            # The verified drag capture contains the same white alignment guide
            # and monochrome lane geometry used for trimming. Keep the wide
            # close-up repeatable instead of preserving a stale full-window
            # capture from an older interface revision.
            guide = cropped.crop((198, 707, 1131, 891))
            guide.save(output_dir / "timeline-snap-guide.png")
            written.append("timeline-snap-guide.png")
    print("updated", len(written), "documentation screenshots")
    if missing:
        print("missing optional captures:", ", ".join(missing))
    if not written:
        raise SystemExit("no UI probe captures were available")


if __name__ == "__main__":
    main()
