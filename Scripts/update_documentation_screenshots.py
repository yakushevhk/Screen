#!/usr/bin/env python3
"""Promote verified native UI-probe captures into documentation screenshots."""
import sys
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]


def crop_window(path):
    image = Image.open(path).convert("RGB")
    width, height = image.size
    pixels = image.load()
    xs = []
    for x in range(width):
        if sum(1 for y in range(height) if max(pixels[x, y]) > 10) > 5:
            xs.append(x)
    ys = []
    for y in range(height):
        if sum(1 for x in range(width) if max(pixels[x, y]) > 10) > 5:
            ys.append(y)
    if not xs or not ys:
        raise ValueError(f"could not find application window in {path}")
    return image.crop((min(xs), min(ys), max(xs) + 1, max(ys) + 1))


def main():
    artifact_dir = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path("/tmp/openstudio-ui-probe")
    output_dir = ROOT / "assets" / "screenshots"
    output_dir.mkdir(parents=True, exist_ok=True)
    mapping = {
        "probe-after-clicks-external.png": ["editor-main.png", "release-canvas-regression.png"],
        "probe-empty-external.png": ["editor-empty.png"],
        "probe-timeline-context-menu-external.png": ["timeline-context-menu.png"],
        "probe-timeline-overlay-drag-external.png": ["timeline-overlay-lanes.png"],
        "probe-timeline-reorder-external.png": ["timeline-drag-reorder.png"],
        "probe-timeline-magnification-external.png": ["timeline-magnification.png"],
        "probe-save-overwrite-external.png": ["save-overwrite.png"],
        "probe-export-complete-external.png": ["release-export-complete.png"],
        "probe-inspector-bottom-external.png": ["audio-mastering-controls.png", "export-share-controls.png", "export-webm-apng-controls.png"],
    }
    written = []
    missing = []
    for source_name, destinations in mapping.items():
        source = artifact_dir / source_name
        if not source.exists():
            missing.append(source_name)
            continue
        cropped = crop_window(source)
        for destination in destinations:
            target = output_dir / destination
            cropped.save(target)
            written.append(destination)
    print("updated", len(written), "documentation screenshots")
    if missing:
        print("missing optional captures:", ", ".join(missing))
    if not written:
        raise SystemExit("no UI probe captures were available")


if __name__ == "__main__":
    main()
