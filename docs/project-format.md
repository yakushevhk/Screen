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
- Timeline clips store source ranges, speed, volume, mute, fades, structural `overlapAfter` transition seconds and optional per-edge `transitionAfter`/`transitionDurationAfter` overrides. Positive overlap means the clip and the next clip coexist on parallel render lanes; the overlapping time is counted once in program duration and rendered as a true crossfade rather than a post-processed boundary effect. Nil transition fields inherit project-wide defaults.
- Zooms/camera layouts/masks/captions/title cards/annotations/shortcuts/cursor ranges/audio segments are typed Codable models. Audio segments may carry segment-relative `volumeKeyframes` (`time` + multiplicative gain), while project settings persist automatic music-ducking enablement/level/attack/release/hold.
- Interaction events use normalized coordinates and source-time timestamps; capture-time drawing events may additionally carry end coordinates or normalized freehand point arrays. When Accessibility capture is available, hover/click/move events may carry `uiElement` role/title/normalized-frame metadata for semantic automatic-zoom analysis.
- The loader resolves packaged relative paths; the saver copies external assets into `media/` and avoids collisions by content comparison, not just file size.
- Explicit decoders preserve backward compatibility when new fields are introduced.

## Settings portability boundary

Visual and export settings are part of the project because they describe the creative output: backgrounds, padding/radius/shadow, device frame and perspective rotation/yaw/pitch, cursor rendering, zoom behavior, capture preferences and export quality controls.

Direct-share webhook destinations, executable-plugin configuration, bearer tokens and share-server tokens are **not** project fields. They live in user-level Application Support/Keychain storage so a shared or committed project cannot accidentally leak upload credentials or service configuration.

This format is intentionally inspectable and repairable with normal JSON tools.
