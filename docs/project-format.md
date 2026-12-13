# `.openstudio` project format

`.openstudio` is a portable package directory using open formats. It is original to this project and is not binary-compatible with proprietary `.screenstudio` files.

Typical contents:

```text
project.json       versioned timeline/project document
metadata.json      package metadata
interactions.json  optional cursor/keyboard/marker timeline
thumbnail.png      generated project thumbnail
media/             copied source media, LUTs, backgrounds, cursor artwork and audio assets
```

## Design rules

- Source media is immutable; edits are data.
- Timeline clips store source ranges, speed, volume, mute and fades.
- Zooms/camera layouts/masks/captions/annotations/shortcuts/cursor ranges/audio segments are typed Codable models.
- Interaction events use normalized coordinates and source-time timestamps.
- The loader resolves packaged relative paths; the saver copies external assets into `media/` and avoids collisions by content comparison, not just file size.
- Explicit decoders preserve backward compatibility when new fields are introduced.

This format is intentionally inspectable and repairable with normal JSON tools.
