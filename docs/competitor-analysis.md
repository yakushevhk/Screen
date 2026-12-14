# Competitor and open-source analysis

This document distills the feature and implementation research used to evolve Open Studio Native. It is a clean-room product/algorithm analysis: no proprietary code or assets are copied.

## Products and open-source projects reviewed

| Product/project | Relevant findings |
| --- | --- |
| Screen Studio | MP4/GIF export choices revolve around resolution, frame rate and compression; 4K costs roughly 4× HD render time. GIF is much slower than MP4 and best under ~1 minute. Recent versions emphasize ProRes variants, hardware-accelerated custom encoders, cursor auto-zoom, camera cutout and sensitive-data masking. |
| Capto | Recording frame-rate choices 10/15/20/25/30/60 fps, countdown up to 20 s, timed recording, cursor show/hide, microphone+computer audio, external camera/mobile input, crop/join/trim, text/shapes/arrows/callouts/blur, volume controls and multiple export formats. |
| FocuSee | Automatic click zooms with editable position/timing; cursor size/style/angle/dynamic direction; 40 cursor styles and 8 click effects; cursor smoothing; hide cursor while idle; click visual and sound feedback. |
| Screenity | Unlimited local recording, drawing while recording, pen/arrow/shapes/text, live privacy blur, camera bubble/backdrop/blur, cursor spotlight/click ripples, push-to-talk, auto-stop alarms, trim/crop/audio edit, MP4/GIF/WebM export. |
| ScreenFlow | Mature callout/annotation model, cursor/foreground-window/freehand callouts, transitions, keystroke display, zoom-and-pan, export presets, hardware-accelerated H.264, optional multi-pass x264 quality, batch export. |
| OBS | Hardware encoding is preferred for low system impact. VideoToolbox on Apple Silicon records H.264/HEVC/ProRes. Practical bitrate examples: 720p30 ≈3 Mb/s, 720p60 ≈6 Mb/s, 1080p30 ≈8 Mb/s, 1080p60 ≈16 Mb/s. Typical quality targets use CRF/CQ-style ranges and 2-second keyframes. |
| Kap | Simple open-source capture workflow, FPS configuration, click highlight, trimming, GIF/MP4/WebM/APNG export, plugin-based share targets. |
| OpenScreen (MIT) | GPU compositor shared by preview/export; cursor telemetry separate from baked video; 240 Hz spring-style cursor smoothing; auto-follow camera uses a separate adaptively smoothed cursor track; auto-zoom plans shots from clicks with opening/closing wide shots, merge/lead/tail/minimum-hold constraints and depth fitting; MP4 tiers 720p/1080p/source at 24/30/60 fps; GIF 15–30 fps; annotations, snapping guides, waveform, motion blur and hardware/GPU export. |
| SmoothCursor (public Swift, no license found) | Confirms the native Swift feasibility of high-end features: 120 Hz telemetry, spring-smoothed cursor, cursor tilt/hide-idle/click styles, automatic zoom from clicks/typing/dwells, adaptive zoom scale fitting, text/arrow/spotlight annotations, chapters, resolution-scale/codec/quality recording settings, export size estimation. Used as product research only; implementation here remains original. |
| Focus Cam (AGPL) | Reinforces useful concepts: spring-physics zoom/cursor animation, adaptive zoom level based on activity spread/type, typing/scroll interest detection, Catmull–Rom cursor smoothing and quality presets. AGPL code is not copied into this MIT project. |

## Concrete implementation conclusions

1. **Cursor capture must remain telemetry, not baked-in pixels.** Re-rendering the cursor enables scale, style, smoothing, hiding, dynamic tilt and crisp output under zoom.
2. **Automatic zoom is a planner, not one zoom per click.** It must ignore the final stop click, preserve opening/closing wide shots, merge close clicks, weight typing/dwells, fit zoom depth to spatial spread, enforce minimum holds and avoid rapid zoom-out/zoom-in yo-yos.
3. **Camera-follow zoom and cursor smoothing are separate tracks.** The visible cursor must remain faithful enough to the hand; the camera target can be smoother and slower.
4. **Spring/easing quality matters.** Zoom duration should scale logarithmically with depth; close zooms should pan between targets rather than fully zoom out.
5. **Export performance is dominated by compositing, blur and motion blur.** Static background/shadow work should be cached; hardware encoding and GPU compositing are essential; blur loops are expensive on CPU fallbacks.
6. **Useful quality controls are concrete.** Users need output aspect/resolution/fps/codec/quality, estimated bitrate/file size, 2-second keyframes and clear tradeoffs. Resolution/fps affect render time far more than compression level.
7. **Recording controls need the same rigor.** Frame rate, resolution scale, codec/quality, countdown, timed recording and cursor visibility are baseline competitor features.
8. **Annotations are expected.** Text callouts, arrows, spotlights, shapes/blur and time ranges are now table stakes across Capto/Screenity/ScreenFlow/OpenScreen.
9. **Preview/export parity is important.** The same render model and timeline-time conversion must drive playback frames and final export.
10. **A ready-made product needs batch/presets/history.** Export presets, custom presets, project packages, hardware fallback behavior, smoke tests and honest platform limits are part of the feature, not polish added later.

## Prioritized implementation matrix

| Priority | Capability | Status |
| --- | --- | --- |
| P0 | Deterministic GPU render/export, display/window/area capture, timeline editing | already implemented |
| P0 | Shot-planner automatic zoom with click/typing/dwell/control-hover detection and no yo-yo timing | implemented |
| P0 | Cursor smoothing amount, spline path, idle hide, dynamic tilt, click styles | implemented, including persistent halo/spotlight emphasis |
| P0 | Recording fps/resolution scale/codec/quality controls | implemented |
| P0 | Export aspect/resolution/fps/codec/quality/estimated bitrate, hardware writer path | implemented across MP4/HEVC/ProRes plus WebM/APNG delivery |
| P1 | Text, arrow and spotlight annotations with timing/fades | implemented; project-wide dip/flash/blur effects plus true overlap-aware two-lane crossfade transitions implemented |
| P1 | Audio ducking, volume automation and mastering controls | implemented: voiceover/transcript/mono-microphone activity duck music with attack/hold/release envelopes; editable segment-relative gain keyframes; loudness/noise cleanup controls |
| P1 | Static backdrop/shadow caching and reduced redundant blur work | implemented |
| P1 | Timed recording/auto-stop | implemented |
| P2 | Custom cursor packs, full 40-style library, click sound pack editor | custom PNG artwork/hotspots + full 40-vector-style library implemented; 8 built-in click sound styles plus portable custom click samples implemented |
| P2 | Drawing/freehand while recording, spotlight mode during capture | capture-time pen/rectangle/arrow/privacy blur/spotlight implemented as editable telemetry; push-to-talk implemented |
| P2 | 3D/perspective device mockups | implemented with Core Image perspective rotation/yaw/pitch plus deterministic float/orbit motion for browser/Mac/iPhone frames; smart vertical crop and portable chapter sidecars implemented |
| P2 | Direct upload plugins | implemented as user-level multipart webhook destinations plus executable upload plugins; true two-pass x264 and shared-composition batch export implemented |
