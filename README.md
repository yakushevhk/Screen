# Open Studio Native

<img src="assets/app-icon-source.png" width="88" align="right" alt="Open Studio Native monochrome app icon">

[![build](https://github.com/yakushevhk/Screen/actions/workflows/build.yml/badge.svg)](https://github.com/yakushevhk/Screen/actions/workflows/build.yml)
[![release](https://img.shields.io/github/v/release/yakushevhk/Screen)](https://github.com/yakushevhk/Screen/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-black.svg)](docs/architecture.md)

**Open-source native macOS screen recorder and polished video editor written in Swift/SwiftUI.**

Open Studio Native is an independent, clean-room reconstruction of the Screen Studio-style workflow: capture a display/window/area with cursor and keyboard context, edit the timeline visually, add cinematic zooms/captions/camera layouts/privacy masks, then export or share the result.

The implementation is original MIT-licensed code. It does **not** include or copy proprietary Screen Studio binaries, source code, assets, or project files.

![Open Studio Native editor](assets/screenshots/editor-main.png)

## Highlights

- Native Swift/SwiftUI editor with a flat total-black Amulet interface, rounded white controls, adaptive compact rails/inspector at narrow widths and high-visibility previews plus a full-width Preview Focus mode
- Display, window and area recording through ScreenCaptureKit
- Pause/resume/restart/cancel, countdown, markers and crash-resilient fragmented capture files
- Floating recording controls with speaker notes/teleprompter
- Cursor, click, scroll, keyboard and marker capture through a CGEvent tap, re-rendered with smoothing, scaling, tilt, idle hiding, 40 built-in vector styles, custom PNG artwork/hotspots, 9 visual click effects, cursor halo/spotlight emphasis and soft/tick/pop/wood or custom click sounds
- Multi-clip timeline with trim/split/duplicate/remove/merge/heal/reorder (`⌘D` duplicates a selected clip), speed, volume, fades, true overlapping crossfades and snap-to-playhead/zoom/marker alignment guides
- Shot-planner automatic zooms from clicks, typing, dwell, scroll, accessibility-semantic control metadata and pixel-hover fallback analysis
- Camera overlay/fullscreen/split/hidden/person-cutout layouts
- Vision face-aware camera framing and person segmentation
- Whisper.cpp word-level transcription with native Speech fallback
- Captions, transcript editing, filler removal, pause tightening and SRT export
- Vision OCR screen-text search and sensitive-data masks
- Music/voiceover tracks, automatic narration-aware music ducking, editable volume automation, waveform inspection, click sounds, FFmpeg speech cleanup, configurable noise reduction and LUFS loudness normalization
- `.cube` LUT grading, flat or perspective/angled device mockups, procedural backgrounds, motion blur and click rings
- Hardware-accelerated MP4/H.264, HEVC, ProRes MOV, WebM/VP9, APNG, GIF and SRT export with aspect/resolution/fps/bitrate/keyframe controls, true two-pass x264 quality mode and shared-composition batch export
- Portable `.openstudio` project packages; automation can preopen one with `OpenStudioNative --open path/to/project.openstudio`
- Local-network sharing, self-hosted share/preset server, configurable webhook destinations and executable upload plugins
- Branded intro, lower-third, centered, glass, bold and outro title cards with accent colors/subtitles/backdrop dimming
- Text, arrow, line, rectangle, ellipse, freehand and spotlight annotations with timing, fades and editable geometry
- Smart vertical reframing that follows cursor/action telemetry for 9:16 social exports
- Timed recording, push-to-talk microphone gating, capture-time pen/rectangle/arrow/text/privacy-blur/spotlight drawing, capture resolution scaling and H.264/HEVC capture-quality controls
- stdio MCP/agent automation with 123 tools

## Screenshots

Documentation preview media uses frames from [Big Buck Bunny](https://peach.blender.org/) © Blender Foundation, licensed [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). Core editor captures are real macOS application windows recorded by `Scripts/ui_probe.py` and promoted with `Scripts/update_documentation_screenshots.py`; feature renders use the same open footage rather than synthetic color-bar test media. See [asset attribution](assets/ATTRIBUTION.md).

| Empty editor | Window capture | Composition render |
| --- | --- | --- |
| ![Empty editor](assets/screenshots/editor-empty.png) | ![Window capture](assets/screenshots/window-capture-frame.png) | ![Composition render](assets/renders/composition-frame.png) |

| Compact 980×640 layout | Intermediate 1180×720 layout |
| --- | --- |
| ![Compact adaptive editor](assets/screenshots/editor-compact.png) | ![Intermediate adaptive editor](assets/screenshots/editor-medium.png) |

### Floating capture controls

![Floating recording and drawing controls](assets/screenshots/recording-draw-controls.png)

The capture HUD stays compact and monochrome over the recording: pause, finish, restart, cancel, marker, pen/rectangle/arrow/text, privacy blur, spotlight, undo and clear remain available without opening the editor.

| Camera overlay | Split camera | LUT grading |
| --- | --- | --- |
| ![Camera overlay](assets/renders/camera-overlay-frame.png) | ![Split camera](assets/renders/camera-split-frame.png) | ![LUT grading](assets/renders/lut-frame.png) |

| Automatic zoom/cursor | Text and arrow annotation | Spotlight annotation |
| --- | --- | --- |
| ![Automatic zoom and cursor](assets/renders/auto-zoom-frame.png) | ![Text, arrow, line and shape annotations](assets/renders/shape-annotations-frame.png) | ![Spotlight annotation](assets/renders/spotlight-frame.png) |

| Custom cursor artwork | Smart vertical crop — left focus | Smart vertical crop — right focus |
| --- | --- | --- |
| ![Custom cursor artwork](assets/renders/custom-cursor-frame.png) | ![Smart vertical crop following left-side action](assets/renders/smart-vertical-left.png) | ![Smart vertical crop following right-side action](assets/renders/smart-vertical-right.png) |

### Perspective device mockup

| Static perspective render | Animated motion controls |
| --- | --- |
| ![Perspective MacBook mockup](assets/renders/perspective-device-frame.png) | ![Device frame motion controls](assets/screenshots/device-motion-controls.png) |

Device frames can stay flat for classic product demos or use rotation/yaw/pitch plus subtle float/orbit motion for a floating presentation-style mockup. The same transform is applied consistently to the recording, frame, cursor and annotations in preview and export.

### Release-candidate QA evidence

| Canvas/device regression | Real MP4 export completed | Save overwrite behavior |
| --- | --- | --- |
| ![Canvas regression](assets/screenshots/release-canvas-regression.png) | ![Export completed](assets/screenshots/release-export-complete.png) | ![Save overwrite](assets/screenshots/save-overwrite.png) |

### One-click visual presets

| Paper Docs | Neon Launch | Orbit Launch |
|---|---|---|
| ![Paper Docs preset](assets/screenshots/visual-preset-paper.png) | ![Neon Launch preset](assets/screenshots/visual-preset-neon.png) | ![Orbit Launch preset](assets/screenshots/visual-preset-orbit.png) |

Twelve coordinated original looks combine background, canvas, device chrome/motion, cursor emphasis, click styling and transitions while leaving every parameter editable afterward.

### Timeline snapping

![Timeline snap guide](assets/screenshots/timeline-snap-guide.png)

Clip-edge trimming snaps to meaningful timeline alignment points — playhead, zoom boundaries and capture markers — with a visible white guide. The snap threshold is pixel-scaled rather than time-fixed, so it stays useful across short and long timelines.

### Timeline magnification

![Timeline magnification on real footage](assets/screenshots/timeline-magnification.png)

The timeline header carries a compact `1.0×–8.0×` magnification control plus `⌘+` / `⌘-` shortcuts. Long projects scroll horizontally instead of compressing every clip into the window; scrubbing, trimming, reordering, snap guides and insertion feedback retain the same magnified coordinate mapping, and a trailing runway keeps the final trim edge reachable at the scroll end.

### Timeline context menus and keyboard editing

![Timeline context menu on real footage](assets/screenshots/timeline-context-menu.png)

Right-click a clip for direct editing actions: select, split at the exact pointer position, split at the playhead when it is inside that clip, duplicate (`⌘D`), move/heal/delete and choose the transition after that boundary. The dedicated **Timeline** menu exposes playback, split, clip movement and magnification commands; selected clips can also move with `⌘⌥←` / `⌘⌥→`, while frame stepping, Delete and Space remain text-field-safe through the editor hotkey layer. `⌘⌥F` toggles Preview Focus without colliding with macOS Page Setup/Preview-pane shortcuts or the system-reserved Shift-Command-F path.

### Direct overlay lane editing

![Editable overlay lanes and snap guide on real footage](assets/screenshots/timeline-overlay-lanes.png)

Zoom, camera-layout, privacy-mask, caption and cursor ranges are editable pills in dedicated timeline lanes. Drag a pill body to move the whole range without changing its duration, drag either end to resize it, and use the same spatial snapping/white alignment guide as clip trimming. Clicking a pill scrolls the inspector to the matching editing section; the complete gesture is one undoable edit, timing changes refresh the visible composition live, and dense five-lane projects remain inside a correctly sized timeline instead of clipping the bottom rows.

### Direct timeline reordering

![Direct clip drag reordering](assets/screenshots/timeline-drag-reorder.png)

Clip bodies can be dragged directly into a new order: the dragged clip follows the pointer, a white insertion guide marks the target boundary, playback scrubbing remains confined to empty timeline background, widened edge strips continue to trim rather than reorder, and playback-timed overlays remain attached to their source scene. The complete drag is checkpointed as one undoable edit.

### Audio mastering

![Audio mastering controls](assets/screenshots/audio-mastering-controls.png)

Export finishing includes speech cleanup, explicit LUFS loudness normalization and adjustable noise reduction. Filters are applied once to final delivery files and are bypassed on internal intermediate masters, preventing double processing in x264/WebM/APNG pipelines.

Smart pause tightening uses FFmpeg silence detection to remove configurable dead time as conservative, undoable source-time timeline cuts. Threshold, minimum pause and padding controls are exposed in the Audio inspector; captions and cursor telemetry remain synchronized through the resulting edits.

### Branded title cards

| Intro template | Lower-third and outro templates | Inspector controls |
| --- | --- | --- |
| ![Intro title card](assets/screenshots/title-card-intro.png) | ![Lower-third and outro title cards](assets/screenshots/title-card-lower-outro.png) | ![Title card controls](assets/screenshots/title-card-controls.png) |

Title cards are editable timeline segments rather than flattened video. Intro/outro templates can dim the underlying frame, while lower-third, centered, minimal, glass and bold templates carry title/subtitle/accent-color/placement/size controls through preview, export, project packages and MCP automation.

### Annotation controls

![Annotation timing and geometry controls](assets/screenshots/annotation-controls.png)

Text, arrow, line, rectangle, ellipse, freehand and spotlight annotations remain editable timing/geometry objects after creation or capture-time drawing. The inspector exposes placement, endpoints, size, fade and timing controls without flattening them into the source media.

### Clip transitions

| Per-boundary transition controls | True overlapping crossfade | Flash at split boundary |
| --- | --- | --- |
| ![Per-boundary transition controls](assets/screenshots/clip-transition-boundary-controls.png) | ![Overlapping crossfade on real footage](assets/screenshots/clip-transition-crossfade.png) | ![Flash clip transition](assets/screenshots/clip-transition-flash.png) |

**Crossfade overlap** is a real timeline overlap rather than a color flash pasted over a hard cut: adjacent clips are decoded on parallel lanes, video is linearly dissolved, audio uses equal-power gain ramps, and overlap-aware timing is shared by preview, export, captions, cursor telemetry and MCP automation. Each boundary can override the project default with its own cut/dip/flash/blur/crossfade type and duration in the Clip inspector; project-wide transition edits remain an intentional batch normalization.

### Capture-time drawing controls

![Capture-time drawing controls](assets/screenshots/recording-draw-controls.png)

Pen, rectangle, arrow, text, privacy-blur and spotlight drawing tools are available in the floating recording controls. Strokes are captured as editable timeline annotations/masks rather than destructively baked into the source video.

### Built-in cursor library

![40 built-in cursor styles](assets/renders/cursor-style-library.png)

### Procedural stock backdrops

![Neon procedural backdrop](assets/screenshots/neon-backdrop.png)

Studio, Forest, Neon, Monochrome, Paper and Waves are generated at render time: resolution-independent open assets with no downloaded stock-art bundle or licensing ambiguity.

### Cursor emphasis and click sounds

| Cursor spotlight render | Emphasis controls | Click sound controls |
| --- | --- | --- |
| ![Cursor spotlight render](assets/renders/cursor-spotlight-frame.png) | ![Cursor emphasis controls](assets/screenshots/cursor-emphasis-controls.png) | ![Click sound controls](assets/screenshots/click-sound-controls.png) |

The cursor can carry a colored halo (also manually verified in preview) or an attention spotlight that dims everything outside a configurable radius. Click feedback supports eight synthesized sound styles or a short custom audio sample packaged with the project.


### Visual click effects

![Nine visual click effects](assets/screenshots/click-effects-ui.png)

Click feedback includes nine resolution-independent procedural visual styles: Ripple, Pulse, Press, Ring, Burst, Glow, Square, Double and Spark. They can be combined independently with the eight synthesized click sounds or a packaged custom sample.


## Requirements

- macOS 14+
- Xcode/Swift 6 command-line toolchain
- Screen Recording permission for capture
- Input Monitoring permission for cursor/keyboard events
- Microphone/camera permissions for narration and presenter video
- Optional: `ffmpeg`/`ffprobe` for GIF, WebM, APNG, two-pass x264, silence detection and audio enhancement
- Optional: `whisper-cli` for fully local open-source transcription fallback

```bash
brew install ffmpeg whisper-cpp
```

Homebrew, `~/.local/bin` and `PATH` installations are detected automatically; `OPENSTUDIO_FFMPEG` and `OPENSTUDIO_FFPROBE` can point at explicit executables when needed.

## Download

Universal Apple Silicon + Intel macOS app archives are published on the [Releases](https://github.com/yakushevhk/Screen/releases) page when available. Each archive targets macOS 14+, has a matching `.sha256` checksum file and is packaged by the automated tag-release workflow. Builds are locally signed rather than notarized; building from source below is the recommended path, and macOS may require right-click → Open for a downloaded prebuilt app.

## Build and run

```bash
git clone https://github.com/yakushevhk/Screen.git
cd Screen
./build.sh
open OpenStudioNative.app
```

The build signs the app with the local `OpenStudio Native Code Signing` identity when present, otherwise ad-hoc. A stable signing identity matters because macOS binds Screen Recording and Input Monitoring permissions to the app's code-signing identity.

## Verify

Run the reproducible smoke test:

```bash
python3 Scripts/smoke_test.py
```

It validates:

- capture-time drawing conversion plus exact MCP surface coverage against the 78 originally discovered tool names
- synthetic camera/audio transient synchronization
- project package creation
- timeline mutation/undo/redo, dip-to-black rendering and true reusable-lane overlap crossfade duration/visual/equal-power-audio validation
- OCR search
- deterministic automatic zoom planning plus controlled synthetic semantic-hover detection
- text/arrow/line/rectangle/ellipse/spotlight annotation persistence and six procedural stock backdrop styles
- composed playback frame capture, including cursor spotlight dimming, animated perspective device-frame rendering and real rotated-device export
- custom cursor packaging/rendering, click-sound sample packaging/mixing and smart vertical reframing
- shape annotations and two-pass x264 bitrate targeting
- export settings, dimensions, bitrate estimation and chapter sidecars
- MP4 export and shared-composition MP4+HEVC+WebM+APNG batch export
- project archive creation
- self-hosted share links, preset synchronization, multipart webhook direct-share upload and executable plugin upload

The current smoke output ends with `SMOKE TEST PASSED`. See [docs/verification.md](docs/verification.md) for the complete manual verification matrix.

## WebM and APNG delivery

![WebM and APNG export controls](assets/screenshots/export-webm-apng-controls.png)

In addition to hardware-encoded MP4/HEVC/ProRes and GIF, exports can target WebM (VP9 video + Opus audio) or looping lossless APNG through the open-source FFmpeg executable. Batch delivery reuses one rendered ProRes master for WebM/APNG so compression does not repeat the visual render.

## MCP / agent automation

Run the MCP server over stdio:

```bash
./OpenStudioNative.app/Contents/MacOS/OpenStudioNative --mcp
```

The server uses `Content-Length` JSON-RPC framing and exposes 123 tools, including exact-name coverage for all 78 tool names discovered in the original product analysis. It can create/edit/search/export projects, control recording, inspect playback, manage presets, transcribe media, scan sensitive content and run QA capture workflows.

See [docs/mcp.md](docs/mcp.md) and [Scripts/mcp_client.py](Scripts/mcp_client.py).

## Sharing and upload destinations

![Export sharing controls](assets/screenshots/export-share-controls.png)

Open Studio Native can share files on the local network without any external service. It also supports user-configured direct-share destinations: multipart webhook uploads with Keychain-stored bearer tokens, plus trusted executable plugins placed in Application Support. Plugins receive the exported file path and print the resulting URL; `Scripts/share_plugins/local_copy.py` is a working example. For internet sharing or team preset synchronization, run the dependency-free self-hosted server:

```bash
python3 Scripts/share_server.py \
  --host 0.0.0.0 \
  --port 8787 \
  --token "$OPENSTUDIO_SHARE_TOKEN"
```

Then configure the server URL in the Export inspector. The token is stored in macOS Keychain. For public internet use, place the server behind HTTPS/a reverse proxy.

Details: [docs/sharing.md](docs/sharing.md).

## Documentation

- [User guide / operator manual](docs/user-guide.md)
- [Architecture](docs/architecture.md)
- [MCP/agent interface](docs/mcp.md)
- [Verification and parity matrix](docs/verification.md)
- [Performance and quality controls](docs/performance.md)
- [Competitor/open-source analysis](docs/competitor-analysis.md)
- [Project package format](docs/project-format.md)
- [Sharing and upload destinations](docs/sharing.md)
- [Reverse-engineering notes](docs/reverse-engineering.md)
- [Release process](docs/releasing.md)
- [Contributing](CONTRIBUTING.md)
- [Security policy](SECURITY.md)
- [Changelog](CHANGELOG.md)

## Current limitations

This is a broad functional reconstruction, not a byte-for-byte clone of a mature commercial product.

- Camera/microphone recording is implemented but needs validation on physical hardware; the development VM exposes no camera/input-audio devices.
- `.openstudio` is an open original package format, not binary-compatible with proprietary `.screenstudio` files.
- Managed proprietary cloud accounts/team administration are not cloned; use the self-hosted share/preset server instead.
- Accessibility-semantic control capture requires the separate Accessibility permission and accessible applications; the pixel-analysis fallback remains approximate for inaccessible/custom-drawn UI.
- Electron-specific QA operations exist for MCP compatibility but intentionally report unsupported in native mode.
- Stock visual assets, animation depth and inspector micro-interactions are simpler than the commercial product.
- Captures are variable-frame-rate by design: ScreenCaptureKit only delivers frames when screen content changes, so low-motion recordings legitimately contain sparse frames (with inflated nominal fps metadata). Timestamps remain correct and exports resample to the chosen constant frame rate.

## License

[MIT](LICENSE)

## Legal note

Open Studio Native is an independent interoperability/research implementation. Screen Studio is a separate commercial product; this repository does not redistribute its binaries, proprietary code or assets.
