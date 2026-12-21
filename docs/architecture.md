# Architecture

Open Studio Native is deliberately native end-to-end: no Electron, Chromium or proprietary helper binary.

## Application layers

| Layer | Files | Responsibility |
| --- | --- | --- |
| App shell | `Sources/StudioApp.swift`, `Sources/Views.swift`, `Sources/StudioTheme.swift` | SwiftUI windows, menus, inspector, timeline, shortcuts and the centralized flat Amulet-black design system |
| Editor state | `Sources/StudioState.swift` | Project state, playback, recording orchestration, undo/redo, presets and sharing actions |
| Capture | `Sources/ScreenRecorder.swift`, `Sources/InteractionRecorder.swift`, `Sources/AreaSelector.swift` | ScreenCaptureKit display/window/area recording, system audio, camera/microphone inputs and CGEvent interaction capture |
| Timeline model | `Sources/Models.swift` | Versioned Codable project model and source-time/playback-time mapper |
| Composition | `Sources/CompositionEngine.swift`, `Sources/RenderEngine.swift` | Deterministic AVFoundation composition plus Core Image visual compositing |
| Export | `Sources/ExportEngine.swift`, `Sources/GIFExporter.swift`, `Sources/SRTExporter.swift` | MP4/HEVC/ProRes/GIF/SRT output |
| Intelligence | `Sources/TranscriptionEngine.swift`, `Sources/WhisperTranscriptionEngine.swift`, `Sources/IntelligenceEngine.swift`, `Sources/CursorHoverAnalyzer.swift` | Transcription, captions, OCR, privacy detection and hover analysis |
| Persistence | `Sources/ProjectStore.swift`, `Sources/PresetStore.swift` | `.openstudio` packages and custom presets |
| Sharing | `Sources/LocalShareServer.swift`, `Sources/RemoteShareClient.swift`, `Scripts/share_server.py` | Local-network links and optional self-hosted sharing/preset sync |
| Automation | `Sources/MCPServer.swift`, `Scripts/mcp_client.py` | stdio MCP server and test client |

## Capture pipeline

1. ScreenCaptureKit produces screen frames and optional system audio.
2. AVCaptureSession can produce camera video and microphone audio as additional tracks in the same recording file.
3. `AVAssetWriter` uses pixel-buffer adaptors and fragmented movie output. Fragmentation keeps partially written recordings readable if the process is killed.
4. Pause/resume adjusts sample timing rather than merely marking time ranges, so paused wall time is excluded from the output.
5. A CGEvent tap records normalized cursor positions, buttons, scroll deltas, keys and markers with uptime timestamps.
6. Recording interactions are aligned to media time and stored next to the capture as JSON, then folded into `.openstudio` projects.

## Timeline timing model

The project distinguishes:

- **source time** — time in immutable source media
- **playback time** — time in the edited timeline after cuts, reordering and speed changes

`TimelineMapper` converts between the two. Interaction events, masks, zooms, captions and shortcuts are rendered in playback time while media frames are sampled in source time.

## Renderer/export pipeline

1. `CompositionEngine` builds an `AVMutableComposition` with the edited clip slices and audio mix. Preview rebuilds are cancellable, skipped for unchanged project/media revisions and reuse file-backed `AVAsset` objects through a modification-aware cache.
2. `RenderEngine` implements `AVVideoCompositing` and synthesizes each output frame with Core Image.
3. Visual operations include backgrounds, device frames, LUTs, masks, zoom interpolation, motion blur, camera layouts, face-aware framing, person segmentation, captions, keyboard overlays, cursor rendering and click rings.
4. The primary writer path uses `AVAssetReader`/`AVAssetWriter` with concurrent video/audio pumps, explicit bitrate, keyframe, frame-rate and hardware-encoder controls.
5. `AVAssetExportSession` remains the compatibility fallback for codec/machine combinations rejected by the custom writer.
6. GIF export first renders a deterministic MP4 and then uses open-source FFmpeg palette generation/dithering.
7. Recording markers are exported as portable `.chapters.txt` sidecars when enabled.

## Intelligence pipeline

- English transcription prefers open-source whisper.cpp with `-ml 1 -sow` word-level SRT timings; native Speech is the fallback/other-language path.
- Vision OCR samples frames and powers screen-text search plus sensitive-data detection.
- Sensitive detections become blur/pixelate/redaction mask segments.
- Pixel-hover analysis compares downsampled neighboring frames and filters broad motion regions before automatic zoom generation.

## Why native Swift

The performance-critical capture/render APIs on macOS are already native: ScreenCaptureKit, AVFoundation, VideoToolbox, Core Image, Vision, Speech and Network.framework. Using them directly removes the browser/Electron bridge and makes deterministic frame composition, permission identity and agent automation simpler.
