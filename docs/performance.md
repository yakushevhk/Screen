# Recording, rendering and export performance

This document describes the concrete quality and performance controls implemented in Open Studio Native and the measurements used to validate them. Numbers are from the development macOS VM and are intended as reproducible engineering evidence, not as a universal benchmark promise.

## Recording quality controls

The Recording inspector and MCP `recording_start` expose:

| Control | Range/value | Effect |
| --- | --- | --- |
| Capture frame rate | 24/30/60/120 fps | ScreenCaptureKit `minimumFrameInterval` target |
| Resolution scale | 25–100% | Even-pixel downscale of the captured display/window/area |
| Capture codec | H.264 or HEVC | Recording encoder selection |
| Capture quality | 10–100% | Bitrate model; higher values retain more detail and use more storage |
| Countdown | 0–20 s | Competitor-style delayed capture start |
| Timed recording | 0–600 s | Automatic stop after the configured duration |
| Cursor visibility | on/off | System cursor can be excluded and re-rendered crisply in post |

The capture bitrate is derived from pixels × frame rate × bits-per-pixel-frame. HEVC uses a lower bits-per-pixel budget than H.264 for comparable quality.

## Export quality controls

The Export inspector and MCP `project_config_update` expose:

- aspect ratio: source, 16:9, 4:3, 1:1, 4:5, 9:16
- resolution tier: source, 720p, 1080p, 1440p, 2160p/4K
- frame rate: 10–120 fps
- codec: H.264, HEVC or ProRes 422
- encoder: automatic/hardware VideoToolbox or true two-pass software x264
- quality preset or manual video bitrate in Mb/s
- audio bitrate in kb/s
- keyframe interval in seconds
- hardware encoder acceleration toggle
- GIF loop toggle and palette quality
- estimated output dimensions, bitrate and file size

The resolution tier preserves the selected aspect ratio: for landscape output it targets the short side (for example 1280×720 for 720p), and for vertical output it targets width (for example 1080×1920). Explicit width/height sliders remain available as an intentional override.

## Render acceleration architecture

1. The preview and export paths use the same deterministic Core Image compositor, preventing preview/export divergence.
2. Static procedural backgrounds, shadows and device frames are cached as rendered images instead of recomputing blur and gradient work for every frame.
3. Cursor interaction events are converted to playback time once per compositor and reused for every frame.
4. Video and audio sample pumps run concurrently through `AVAssetReader`/`AVAssetWriter`.
5. Batch export shares one composed timeline/render model across MP4, HEVC, ProRes, WebM, APNG and GIF outputs instead of rebuilding the project once per format. GIF batching also reuses the batch MP4 as its intermediate.
   - Two-pass x264 deliberately trades wall time for compression efficiency: the shared composition is first rendered to a ProRes intermediate, then FFmpeg/libx264 performs analysis and encoding passes. The smoke test verifies that the manual bitrate target is approached closely.
6. Hardware VideoToolbox encoding is requested by default; if the codec/machine combination is unsupported, export falls back to the compatibility `AVAssetExportSession` path. Audio finishing is an additional FFmpeg remux/filter pass after the video encode; use speech cleanup/normalization for final delivery, but expect a small additional wall-time cost. Intermediate delivery masters bypass finishing so x264/WebM/APNG pipelines do not apply noise reduction or loudness normalization twice.
7. Smart vertical reframing uses the same affine content transform for pixels, cursor, masks, zooms and annotations. It does not render a separate intermediate canvas, but it does crop/scale more pixels than a letterboxed fit.
8. Resolution scale, output resolution and frame rate are the largest practical render-time levers. ProRes is fast to encode but large; GIF palette generation is CPU-heavy and should be reserved for short clips.
9. Preview composition rebuilds are debounced for continuous overlay/clip editing, cancellable and skipped when the project/media revision hash is unchanged. Source `AVAsset` objects are reused through a modification-aware cache, so timeline edits do not repeatedly pay media metadata loading costs.
10. Timeline filmstrip thumbnails are keyed by stable media file revisions rather than transient trim gestures and are stored in an `NSCache`, preventing decode storms while dragging, trimming or reordering clips.
11. Voice-activity intervals used by music ducking are cached by media file modification revision, avoiding repeated full-audio analysis during unrelated composition refreshes.
12. Vision OCR/privacy scans keep media-frame extraction serial, then analyze small fixed batches concurrently, using available Neural Engine capacity without unbounded memory growth on long recordings.

## Measured verification results

Development VM measurements after the custom writer pipeline was implemented:

| Output | Media | Settings | Wall time | Verified result |
| --- | --- | --- | --- | --- |
| MP4/H.264 | 8 s | 1280×720, 30 fps, manual 4 Mb/s | ≈2.9 s | 8 s H.264 video + AAC audio, correct dimensions |
| Vertical MP4 | 8 s | 1080×1920, 30 fps | export succeeded | exact 1080×1920 dimensions |
| HEVC MOV | 8 s | 1280×720, 24 fps | ≈2.2 s | HEVC video + AAC audio |
| ProRes MOV | 8 s | 1280×720, 24 fps | ≈1.8 s | `prores` video stream verified |
| GIF | 8 s | 1280×720, 20 fps, high palette | ≈7.8 s | exact 1280×720 GIF, 20 fps |
| Smoke MP4 | 3 s | 1280×720, 30 fps, manual 3 Mb/s | ≈2.6 s | CI smoke export passed |
| Smoke batch | 3 s | shared composition MP4+H.264/HEVC plus shared-master WebM/APNG | included in CI | both files created at correct dimensions/codecs |
| Two-pass x264 | 8 s | 1280×720, 20 fps, manual 2 Mb/s | export succeeded | H.264 `20/1`, 160 frames, video bitrate ≈1.966 Mb/s |

A real ScreenCaptureKit recording was started through MCP with HEVC, 30 fps and 50% resolution scale while an animated browser page was visible and real mouse/keyboard input was generated. The resulting 8.03 s file was HEVC 800×600 with 173 frames and 16 cursor/click/key/scroll events in the interaction sidecar. Importing that capture into a project loaded the sidecar, generated one automatic follow-cursor zoom shot and exported an 8.03 s 1280×720 HEVC edit in ≈1.5 s. ScreenCaptureKit still emits sparse frames when little changes; it does not need duplicate-frame synthesis for correctness.

## Practical recommendations

- Use 30 fps for normal product demos; use 60 fps when cursor/gameplay motion must feel fluid.
- Use 720p for quick drafts, 1080p for normal publishing and source/4K only when small text must remain crisp.
- Use H.264 for maximum compatibility, HEVC for smaller high-quality files and ProRes for editing intermediates.
- Use a 2-second keyframe interval for normal web delivery.
- Keep motion blur enabled for cinematic output; disable it or lower output resolution when render time matters more than motion smoothing.
- Keep GIFs short. MP4/HEVC are substantially faster and smaller for long recordings.
- Use batch export when the same edit must be delivered as both H.264 and HEVC; do not run two unrelated exports.
- Use x264 two-pass for final compression-sensitive H.264 delivery. Use hardware encoding for interactive iteration because it is substantially faster.
