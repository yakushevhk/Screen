# MCP / agent interface

Run:

```bash
./OpenStudioNative.app/Contents/MacOS/OpenStudioNative --mcp
```

The server speaks JSON-RPC over stdio with `Content-Length` headers. A small dependency-free Python client is included at `Scripts/mcp_client.py`.

## Surface

The server currently exposes **123 tools**. `analysis/mcp-tool-scan.txt` contains the 78 exact tool names discovered during analysis of the original application; the smoke test verifies that none are missing.

Major groups:

- project: open/save/export/search/undo/redo/config/recent/archive/rename/assets
- timeline: clips, automatic zoom generation, layouts, masks, captions, annotations, shortcuts, cursor ranges and audio tracks
- transcript: generate/get/replace/cut/fillers/pauses/SRT
- recording: lifecycle, pause/resume/restart/cancel, markers, windows/devices, recovery and preferences
- playback: playhead positioning and frame capture
- presets: create/apply/list/update/remove plus self-hosted synchronization
- export/share: file export, shared-composition batch export, bitrate/file-size estimation, chapter sidecars, local links, self-hosted links, direct webhook destinations and executable share plugins
- QA: screenshots, window listing and end-to-end record/export automation

Electron-only QA operations (`qa_eval_js`, `qa_reload_window`, `qa_install_and_restart`, `qa_screenshot_element`) remain exposed for exact-name compatibility but intentionally return explicit native-mode unsupported errors.

## Minimal Python example

```python
import sys
sys.path.insert(0, "Scripts")
from mcp_client import MCPClient

client = MCPClient()
try:
    client.tool("project_create_from_video", {
        "mediaPath": "/tmp/input.mp4",
        "projectPath": "/tmp/demo.openstudio"
    })
    client.tool("zoom_generate_automatic", {"projectPath": "/tmp/demo.openstudio"})
    client.tool("annotation_add", {
        "projectPath": "/tmp/demo.openstudio",
        "kind": "text", "start": 0.5, "end": 2.0,
        "x": 0.5, "y": 0.2, "text": "OpenStudio"
    })
    print(client.tool("project_export", {
        "projectPath": "/tmp/demo.openstudio",
        "outputPath": "/tmp/demo-export.mp4"
    }))
finally:
    client.close()
```

## Useful automation operations

### Clip editing

`timeline_split`, `clip_update`, `clip_duplicate`, `clip_remove`, `clip_merge` and `clip_move` operate on the real project timing model. `clip_duplicate` accepts `index` or `id`, inserts the copy immediately after the source clip, returns `clipID`/`index`, moves outgoing boundary-transition ownership to the copy and ripples later playback-timed overlays/audio insertion points. `clip_remove` performs the inverse ripple operation, shortening or removing overlay ranges inside the deleted scene instead of leaving them attached to unrelated following footage. Splitting keeps an outgoing transition on the right-hand remainder; healing preserves the second clip's outgoing edge.

### Audio mastering

`project_config_update` accepts export audio-finishing fields:

- `enhanceAudio` — conservative speech cleanup plus legacy −16 LUFS normalization.
- `audioLoudnessNormalizationEnabled` / `audioLoudnessTargetLUFS` — explicit loudness target (`−24…−8` is the UI range).
- `audioNoiseReductionStrength` — `0…1`, mapped to a measured FFmpeg `afftdn` reduction strength.
- `pauseTighteningThresholdDB`, `pauseTighteningMinimumDuration`, `pauseTighteningPadding` — persisted defaults used by pause tightening.
- `audioDuckingEnabled`, `audioDuckingLevel`, `audioDuckingAttack`, `audioDuckingRelease`, `audioDuckingHold` — automatic music ducking under voiceover/transcript/mono-microphone voice activity.

`audio_add` and `audio_update` accept `volumeKeyframes` as `[{ "time": seconds, "volume": gain }]`. Times are relative to the audio segment start; gain multiplies the segment `volume` trim and is linearly interpolated in the composition. Example:

```python
client.tool("audio_update", {
    "projectPath": "/tmp/demo.openstudio",
    "index": 0,
    "volumeKeyframes": [
        {"time": 0.0, "volume": 0.2},
        {"time": 0.8, "volume": 1.0},
        {"time": 8.0, "volume": 1.0},
        {"time": 9.0, "volume": 0.0},
    ]
})
```

`audio_detect_silence` returns raw FFmpeg-detected ranges for inspection. `transcript_tighten_pauses` applies them as non-destructive source-time timeline cuts; optional `thresholdDB`, `minimumDuration` and `padding` arguments override the project defaults for that invocation. Captions are remapped after the cut and clips are preserved if tightening would otherwise empty the movie. Example:

```python
client.tool("transcript_tighten_pauses", {
    "projectPath": "/tmp/demo.openstudio",
    "thresholdDB": -38,
    "minimumDuration": 0.65,
    "padding": 0.16
})
```

Finishing is applied once to final MP4/HEVC/ProRes/WebM audio outputs. GIF/APNG carry no audio; intermediate ProRes masters used internally by two-pass x264 or shared batch delivery are deliberately not pre-processed.

### Title cards

`title_card_add`, `title_card_update` and `title_card_remove` manage branded overlay cards. Fields are `template` (`intro`, `outro`, `lowerThird`, `centered`, `minimal`, `glass`, `bold`), `title`, `subtitle`, `start`, `end`, normalized `x`/`y`, `size`, `accentHex` and `dim` for intro/outro backdrop shading. Example:

```python
client.tool("title_card_add", {
    "projectPath": "/tmp/demo.openstudio",
    "template": "lowerThird",
    "start": 0.4, "end": 3.0,
    "title": "New editor workflow",
    "subtitle": "Native Swift build",
    "accentHex": "#FFD166"
})
```

### Accessibility semantic hover metadata

`accessibility_probe` inspects the macOS Accessibility element at normalized screen coordinates (`x`, `y` in `0…1`) and returns `trusted`, `role`, `title`, normalized frame and whether the role is interactive. Pass `prompt: true` only for interactive setup flows; passive automation should use the default non-prompting mode. During recording, `semanticUIElementCaptureEnabled` controls whether semantic hit-test metadata is stored on interaction events and whether interactive controls emit high-confidence hover events for automatic zoom planning.

Important permission boundary: `accessibility_probe` runs in the MCP/helper process. macOS TCC can trust that process independently from the normally launched `OpenStudioNative` app, so a trusted probe does not prove the app itself can capture accessibility metadata. Validate the exact app entry in System Settings when real capture produces no semantic events.

### Cursor artwork

`project_config_update` accepts `cursorCustomImagePath`, `cursorHotspotX` and `cursorHotspotY`. Paths are copied into `.openstudio` packages on save and resolved back to absolute paths on load. Use transparent PNG artwork; hotspots are normalized from the artwork's top-left corner.

### Clip transitions

`project_config_update` accepts project-wide default transition fields `clipTransitionStyle` (`cut`, `crossfade`, `fade`, `flash`, `blur`) and `clipTransitionDuration` (`0.12…1.5` seconds). `crossfade` materializes structural per-boundary `overlapAfter` values, places adjacent clips on parallel composition lanes, linearly dissolves simultaneous video and equal-power-crossfades audio; total timeline duration is overlap-aware and decreases by each overlap. Playback-timed overlays are ripple-remapped through overlap changes, preferring the incoming scene inside ambiguous overlap regions. Switching project-wide style/duration is an intentional batch operation: it normalizes boundaries and clears per-edge overrides.

`clip_update` accepts per-boundary `transitionAfter` (`cut`, `fade`, `flash`, `blur`, `crossfade`, or `inherit`) and `transitionDurationAfter` (`0.12…1.5`). A crossfade override stores the same duration structurally in `overlapAfter`; a legacy override clears overlap and does not shorten the timeline. Direct `overlapAfter` remains supported for advanced automation and now creates a per-edge crossfade override rather than rewriting the project-wide default. Unrelated clip/settings edits preserve custom boundary values. Example:

```json
{"index": 0, "transitionAfter": "flash", "transitionDurationAfter": 0.35}
```

Use `{"index": 0, "transitionAfter": "inherit"}` to restore project-default inheritance. Project-wide batch example:

```json
{"clipTransitionStyle": "crossfade", "clipTransitionDuration": 0.45}
```

### Cursor emphasis and device motion

`project_config_update` accepts device-frame animation fields `deviceFrameMotion` (`none`, `float`, `orbit`), `deviceFrameMotionAmount` (`0…1`) and `deviceFrameMotionSpeed` (`0.05…1.5`). It also accepts `cursorEmphasis` (`none`, `halo`, `spotlight`), `cursorEmphasisRadius` (`0.04…0.3` normalized), `cursorEmphasisDim` (`0…0.85`) and `cursorEmphasisColorHex` for halos. The emphasis follows the same smoothed cursor position as the rendered cursor and is part of the actual composition pipeline.

### Semantic hover analysis

`cursor_detect_hover_changes` now returns connected-component UI-change candidates with `x`, `y`, `width`, `height`, `score`, `fillRatio` and `controlLike`. Control-shaped localized changes receive stronger automatic-zoom interest than broad/sparse pixel motion. This is pixel/vision heuristics, not accessibility-tree introspection.

### Click sound packs

`project_config_update` accepts `clickSoundsEnabled`, `clickSoundStyle` (`soft`, `tick`, `pop`, `wood`), `clickSoundVolume` (`0…2`) and `clickSoundCustomPath`. A custom sample is copied into `.openstudio/media` when the project is saved and is inserted at remapped click/mouse-down playback times during composition. Built-in styles are synthesized locally and need no asset.

### Smart vertical export

Set these fields together:

```json
{
  "exportAspectRatio": "9:16",
  "exportResolution": "720p",
  "exportSmartVerticalReframe": true
}
```

The renderer scales landscape source video to fill the vertical viewport and pans horizontally toward cursor/action telemetry while clamping empty edges.

### Encoder selection

Set `exportEncoder` to `automatic`, `hardware` or `x264-2pass`. The x264 path requires FFmpeg, renders a ProRes intermediate from the same composition, then runs true libx264 pass 1/2 encoding. Manual `exportBitrateMbps` is used as the two-pass target.

### Push-to-talk recording

`recording_start` accepts `pushToTalkEnabled` and `pushToTalkKeyCode` (`61` Right Option, `58` Left Option, `49` Space). Microphone sample buffers are dropped while the key is up, preserving synchronized gaps in the written track.

### Perspective device mockups

`project_config_update` accepts `deviceFrameRotation` (degrees, approximately ±18), `deviceFrameYaw` and `deviceFramePitch` (normalized `-1…1`). These controls apply only when `deviceFrame` is `browser`, `macBook` or `iPhone`. The transform is performed inside the real Core Image composition pipeline, so preview and export remain visually consistent.

### Direct-share destinations

Create a user-level webhook destination without storing credentials in a project:

```python
client.tool("share_destination_configure", {
    "name": "Team CDN",
    "url": "https://uploads.example.com/video",
    "fileField": "file",
    "responseURLPath": "result.url",
    "token": "secret-token"  # optional; stored in macOS Keychain, not destination JSON
})
print(client.tool("share_upload_destination", {
    "mediaPath": "/tmp/demo-export.mp4",
    "destination": "Team CDN"
}))
```

`share_destination_list` also discovers executable files in `OPENSTUDIO_SHARE_PLUGINS` or `~/Library/Application Support/OpenStudioNative/SharePlugins`. A plugin receives the media path as argv[1] and prints the final URL/status to stdout. Remove destinations and keychain tokens with `share_destination_remove`.

### Batch export

```python
client.tool("export_batch", {
    "projectPath": "/tmp/demo.openstudio",
    "outputDirectory": "/tmp/delivery",
    "baseName": "demo",
    "formats": ["mp4", "hevc", "webm", "apng", "gif"]
})
```

Outputs are named `demo-mp4.mp4`, `demo-hevc.mp4`, `demo-webm.webm`, `demo-apng.apng`, `demo-gif.gif` and so on. AVFoundation formats share one composition; WebM/APNG share one rendered ProRes delivery master; GIF reuses the batch MP4 intermediate instead of rendering the timeline twice. WebM uses VP9 + Opus. APNG loops, is lossless and intentionally drops audio.

## Environment variables

- `OPENSTUDIO_SHARE_SERVER` — default self-hosted share server URL
- `OPENSTUDIO_SHARE_TOKEN` — default bearer token for that server
- `OPENSTUDIO_CAPTURE_DEBUG` — enables capture-stage diagnostics on stderr for debugging
- `OPENSTUDIO_SHARE_DESTINATIONS` — optional alternate share-destination JSON path for automation/tests
- `OPENSTUDIO_SHARE_PLUGINS` — optional alternate executable share-plugin directory

Prefer the Export inspector + Keychain token storage for interactive app use.


## Visual presets

`visualPreset` applies a coordinated built-in visual look (background/canvas/device/motion/cursor/click/transition styling), not merely a preset label. Available values include `studio-dark`, `clean-light`, `social-bold`, `minimal`, `presentation`, `warm-sunset`, `paper-docs`, `neon-launch`, `forest-webinar`, `mono-minimal`, `waves-creator` and `orbit-launch`.
