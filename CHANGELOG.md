# Changelog

## Unreleased

## 0.7.0 — verified native polish and editor depth

- Automated GitHub release pipeline: version tags validate matching app/changelog metadata, rebuild and smoke-test the app on macOS, package the `.app` with its icon and code signature, verify the archive contents, attach a SHA-256 checksum and publish release notes extracted from this changelog; the same workflow can be dry-run without publishing
- Release builds are universal Apple Silicon + Intel binaries with an explicit macOS 14.0 deployment target, replacing the previous host-only arm64 archive whose Mach-O metadata incorrectly required macOS 26; executable architecture/deployment metadata is validated before packaging
- Continuity Camera metadata is declared correctly, removing the AVFoundation runtime warning when presenter-camera discovery includes iPhone cameras
- CI media-tool installation is deterministic and architecture-aware: Intel runners use SHA-256-pinned static FFmpeg/ffprobe test binaries instead of spending an hour compiling Homebrew dependencies from source, while Apple Silicon keeps fast no-upgrade Homebrew installation; the app now discovers user-local/PATH media tools and honors explicit `OPENSTUDIO_FFMPEG`/`OPENSTUDIO_FFPROBE` overrides instead of recognizing only Homebrew locations
- Open-source project hygiene: GitHub private vulnerability reporting is enabled and `SECURITY.md` now links reporters directly to the coordinated private advisory flow
- Finder document integration: `.openstudio` is now exported as a real macOS package/document type, so saved projects are represented as single documents in Finder and double-clicking one routes it into the running editor through an application-delegate open pipeline (including launches where the open event arrives before the first window finishes appearing)
- Cross-architecture playback hit-testing: the circular transport returns to stable native SwiftUI hit routing in a dedicated ordinary-layout strip beneath the layer-backed player, remains visibly present but disabled before media loads, refreshes its enabled hit registration when media first becomes editable, and no longer races a simultaneous canvas focus gesture after physical-probe evidence showed the control was unreachable by real mouse input on the Apple Silicon runner even though it was visible and exposed correctly through Accessibility
- Passive-video canvas input: the preview now includes a native click-through surface even though the AVPlayer layer itself is passive, so the first physical click on the canvas reliably ends field-editor text input and resigns inspector text focus instead of being consumed by window activation or incidental SwiftUI hit-test fallback
- Exhaustive native verification round: the strict physical-input macOS probe now passes 53 end-to-end assertions with zero AXPress fallbacks, covering playback/menus/hotkeys, direct timeline trimming/reordering/overlay lanes, inspector text/checkboxes/scrolling, export-format selection and save-panel export, ScreenCaptureKit pause/marker/stop/import, floating drawing controls, compact/medium adaptive layouts and the empty state; documentation screenshots are regenerated from those verified captures
- Adaptive/editor verification round: narrow windows switch the left rail to icon-only controls and compact the inspector instead of clipping the preview/timeline, the minimum window is reduced to 980×640, dense top-bar status text collapses at compact widths, icon-only controls expose explicit accessibility labels/identifiers, launch-time `--open` project loading is supported, SF Symbols are runtime-validated in CI, and a native CGEvent UI probe harness exercises the real application window rather than only headless MCP state
- Native end-to-end hardening: software H.264 export and recording no longer pass encoder-dependent quality compression keys that can abort AVAssetWriter creation on virtualized/older GPUs, timeline filmstrips sample the actual trimmed/split source range without trim-drag decode storms, recording/quick-export HUD changes avoid transition rendering on fragile Metal stacks, default accent callout pills render as inverse-white Amulet controls instead of legacy blue, and the smoke suite exercises a real software-H.264 export path
- Amulet black interface redesign: the editor chrome is a flat total-black CapCut-style workspace with rounded white inverse-accent controls, monochrome recording/drawing chrome, larger preview rounding, full-width Preview Focus mode, white timeline guides, neutral overlay lanes and black canvas defaults with zero shadow and white cursor/click accents; documentation captures were refreshed on real Big Buck Bunny footage with a rerun-safe repeatable screenshot color/default-alignment script
- Editing speed and correctness: preview composition rebuilds are cancellable and skipped for unchanged project/media revisions, file-backed `AVAsset` metadata is reused across rebuilds, timeline thumbnails use stable media-revision cache keys, OCR/privacy analysis reuses media decoding resources across samples, split/heal now preserve transition ownership correctly, selected clips can be duplicated from the context menu/Timeline menu, MCP or `⌘D`, and clip deletion now ripple-remaps/shortens playback-timed overlays instead of leaving them attached to unrelated footage; continuous clip trim/speed edits are debounced, checkpointed as one undoable gesture and ripple-remap overlays at gesture end
- Final polish round: clicking a clip body now positions the playhead at the clicked time (standard NLE behavior) without conflicting with reorder drags or edge trims; composition refresh preserves playback state so background analysis finishing mid-watch can no longer freeze playback with a stale playing indicator; the transport button resets correctly when playback reaches the end naturally; the preview player no longer shows duplicate native chrome overlapping the custom transport row; manually adding a caption auto-enables caption rendering; switching a title card template repositions it to the template default only while it still sits on a default position; whitespace-only keyboard overlays no longer render as empty pills and overlays can no longer be zero-duration at the end of the timeline
- Release-regression defect fixes: the export save panel now explicitly defaults beside the project package instead of reusing a last-visited directory inside the `.openstudio` bundle; timeline outer height and scroll clipping are coupled correctly so magnified clip filmstrips can no longer paint outside the timeline container; Open routes video files to the media importer, reports invalid files in plain language and validates before the discard-unsaved prompt; the Privacy masks inspector has a manual **Add mask** button matching its empty-state copy
- Export cancellation: the progress control now has a Cancel button; the AVAssetWriter pipeline checks cancellation inside sample pumps, WebM/APNG/GIF/x264 FFmpeg passes run through a cancellation-aware process runner that terminates the encoder instead of leaving it orphaned, and partial output files are removed on cancel
- Recording reliability hardening: millisecond capture filenames prevent same-second restart collisions, ScreenCaptureKit stream errors are surfaced instead of silently recording nothing, double-stop reentrancy is guarded, timed-recording auto-stop no longer fires after a manual stop/restart race, and failed writers expose their partial capture for recovery
- Crash recovery validation: interrupted-recording detection ignores zero-length/tiny partials (≤1 KB), and recovery metadata is written atomically alongside the fragmented `.mov` capture
- Recording input transparency: microphone/camera permission is requested before countdown so the privacy prompt is never captured, missing devices or denied permission produce explicit warnings inside the floating recording HUD (visible even when the editor is hidden), and recording start refuses when the target volume has under 500 MB free
- Dock visibility correctness: the Dock/Cmd-Tab presence during recording now follows the explicit "Hide editor while recording" setting instead of always hiding
- Project save durability: `project.json`, metadata and interaction sidecars write atomically, so a crash or power loss mid-save cannot truncate a previously valid project
- Export pipeline deadlock fixes: FFmpeg stderr/stdout pipes are drained while processes run in WebM/APNG/GIF/x264 delivery, audio mastering and ffprobe paths, removing a freeze risk on long verbose encodes; successful smoke-test workdirs are cleaned by default so repeated verification no longer fills small disks (opt out with `OPENSTUDIO_SMOKE_KEEP_WORKDIR=1`), and the app reclaims stale generated click-tracks/delivery masters from its temp directory on launch
- Direct overlay lane manipulation: zoom, camera-layout, privacy-mask, caption and cursor pills can be moved/resized directly in dedicated timeline lanes with stable one-to-one pointer tracking, duration-preserving body drags, minimum-length edge clamps, spatial snapping/white guides, one undo checkpoint per gesture, live composition refresh and correct save/reopen persistence
- Overlay inspector navigation: clicking a lane pill scrolls the inspector to the matching editing section; dense five-lane timelines use a correctly coupled compact layout so caption/cursor rows remain visible instead of clipping
- Project-open correctness: visual-overlay live-update hooks no longer mark a freshly opened project dirty before the user edits it
- Timeline magnification: view-only `1.0×–8.0×` controls, `⌘+`/`⌘-` shortcuts, horizontal scrolling for long projects, consistent magnified scrub/trim/reorder coordinates and trailing runway so final trim edges remain reachable
- Editing hotkey correctness: fallback split handling now uses `⌘B` like the menu, fixing a regression where `⌘S` could split instead of saving
- Timeline context menus and command organization: right-click clip actions include exact pointer-position split, move/heal/delete and per-boundary transition choices; a dedicated Timeline menu exposes playback/split/move/magnification commands with `⌘⌥←`/`⌘⌥→` reordering shortcuts and macOS cursor affordances
- Composition swap polish: player replacement now pre-seeks the new item and briefly covers the decode ramp with a correctly rendered target frame from the new composition, eliminating intermittent black flashes after structural clip edits without showing stale pre-edit content
- Direct timeline drag-reordering: clip bodies follow horizontal drags with a white insertion guide, one-undo gesture checkpointing and no accidental playhead scrubbing; timeline scrubbing is isolated to empty background, trim hit targets use comfortable invisible zones, playback-timed overlays remap with their source scene (including boundary-aligned endpoints) and MCP `clip_move` smoke coverage validates order reversal/restoration
- Per-boundary transition polish: Clip inspector and MCP can override each edge with cut/dip/flash/blur/crossfade plus an independent duration, reset back to project inheritance, preserve custom values through unrelated edits and keep project-wide transition changes as intentional batch normalization
- True overlapping crossfade transitions: structural per-boundary `overlapAfter` timeline semantics, reusable parallel video/audio lanes, linear two-source video dissolves, equal-power audio crossfades, overlap-aware playback/export duration, ripple remapping of playback-timed overlays, undo/redo coverage and preservation of existing cut/dip/flash/blur boundary effects
- Competitor-grade audio gain riding: automatic music ducking uses voiceover segments, transcript/caption timing and adaptive mono-microphone voice activity; editable segment-relative volume automation keyframes persist in projects and render through preview/export; attack/hold/release/ducked-level controls avoid simplistic pumping; audio automation undo/redo preserves playhead position and live preview composition invalidates on gain edits
- Accessibility-semantic hover capture: macOS Accessibility hit-testing records interactive control role/title/frame telemetry, resolves child labels to parent controls, excludes invisible recorder chrome, feeds automatic zoom planning, preserves pixel-analysis fallback when permission/accessibility trees are unavailable and exposes direct Screen/Input/Accessibility privacy-pane controls in Recording settings

## 0.6.0 — capture-time text and smart dead-time removal

- Smart pause/dead-time tightening: configurable FFmpeg silence threshold, minimum duration and edge padding; synchronized caption remapping, undoable timeline cuts, MCP overrides and robust long-recording stderr handling
- Capture-time text annotations: on-screen text entry during recording converts to editable timeline text annotations rather than baked ink, with keyboard telemetry suppression while typing
- Visual click-effect library expanded to nine original resolution-independent styles (Ripple/Pulse/Press/Ring/Burst/Glow/Square/Double/Spark), coordinated with visual presets
- Fixed stale preview invalidation for direct cursor/click/color settings edits in already-open projects through centralized debounced composition refresh
- Recreated public documentation screenshots/render previews with real open Big Buck Bunny footage and explicit CC-BY asset attribution instead of synthetic color-bar test media

## 0.5.0 — title cards, audio mastering, snapping and visual preset polish

- Expanded one-click visual presets to twelve coordinated original looks controlling canvas, device motion, cursor emphasis, click styling and transitions, with identical SwiftUI/MCP behavior
- Timeline trim snapping: clip-edge dragging now aligns to playhead, zoom boundaries and capture markers with a visible guide and pixel-scaled snap threshold
- Configurable audio mastering: explicit LUFS loudness normalization and noise-reduction strength using open-source FFmpeg filters, applied once to final MP4/HEVC/ProRes/WebM delivery while internal intermediates bypass duplicate processing
- Branded title cards: editable intro, lower-third, centered, minimal, glass, bold and outro templates with subtitle/accent/placement/backdrop-dim controls, deterministic preview/export rendering, project persistence and MCP automation

## 0.4.0 — cinematic delivery, semantic hover and release-candidate regression fixes

- Application bundle metadata corrected to report release version 0.4.0
- Cinematic device-frame motion: deterministic float/orbit animation with amount/speed controls, presentation preset integration, MCP settings and smoke-verified composed-frame changes
- Open procedural stock pack: Studio/Forest/Neon/Monochrome/Paper/Waves resolution-independent backdrops plus four additional synthesized click sound styles (Bubble/Mechanical/Deep/Snap)
- Control-shaped hover analysis: connected-component UI-change detection with fill/confidence metadata feeding automatic zoom interest, validated against a controlled synthetic hover video
- Project-wide clip transitions: cut/dip-to-black/flash/blur styles with duration control, rendered in the real composition pipeline and smoke-verified at a continuous split boundary
- Release-candidate regression fixes: Save now overwrites the open package (with separate Save As), prevents nested-package defaults, and automatic-zoom regeneration preserves existing automatic shots when no stronger replacement plan exists

## 0.3.0 — capture drawing, perspective mockups and share plugins

- Perspective device mockups: rotation/yaw/pitch controls for browser, MacBook and iPhone frames, rendered in the real preview/export Core Image pipeline and showcased by the Presentation preset
- Direct-share destinations: user-level multipart webhooks with Keychain-stored bearer tokens, executable upload plugins, MCP management tools, a working local-copy example plugin and smoke-tested multipart payload/response parsing
- Capture-time drawing tools in the floating recorder: freehand pen, rectangle, arrow, privacy blur and spotlight, with presenter feedback overlay, undo/clear controls and conversion to editable annotations/masks instead of destructive baked ink
- Capture drawing conversion is covered by a lightweight compiled runtime test inside the standard smoke test; freehand rendering is visually verified
- Built-in cursor library expanded to the full competitor benchmark of 40 vector styles
- Cursor hotspots now use per-style anchor points and rotate around the active hotspot, keeping arrows, shapes, tools and resize cursors aligned with recorded click positions
- Smoke coverage now persists/renders the magnifier cursor style; all 40 styles were render-validated into a documented contact sheet
- Canvas padding/radius/shadow/perspective sliders now refresh the composition automatically after a short debounce; manual QA verified live perspective adjustment without an Apply click
- Hide-editor capture semantics corrected: the titled editor window can be intentionally included when the user keeps it visible, while floating controls/notes/drawing overlays remain excluded
- Click sound packs: four originally released built-in synthesized styles, custom short audio samples packaged into projects, volume control and timeline-remapped export mixing
- Cursor emphasis modes: persistent halo and attention spotlight with radius/strength/color controls, composited in the real preview/export pipeline and smoke-verified by corner-dimming analysis
- WebM/VP9+Opus and looping lossless APNG delivery formats through open-source FFmpeg, with batch export reusing one rendered ProRes delivery master
- Manual QA verified live capture drawing, spotlight conversion, undo behavior, click-through mode, perspective controls, webhook/plugin rows, click-sound controls and direct-share layout

## 0.2.2 — competitor-feature depth update

- True two-pass software x264 export using a ProRes intermediate, FFmpeg/libx264 analysis/encode passes, manual bitrate targets, AAC audio and fast-start MP4 output
- Rectangle, ellipse and line annotations joining text, arrows and spotlights, all transformed consistently through zoom/crop/vertical-reframe geometry
- Built-in cursor library expanded from 8 to 18 vector styles, including outline/bold/small/large arrows, target, precision, pen, laser, hollow dot and touch variants
- Push-to-talk microphone capture with Right Option/Left Option/Space key selection; samples are gated in real time while preserving synchronized gaps
- Smoke verification now covers shape annotation persistence/rendering and two-pass x264 codec/frame-rate/bitrate targets
- Focused manual UI QA verified x264 export completion, push-to-talk controls, the 18-style cursor picker and conditional annotation-shape geometry controls

## 0.2.1 — readiness and delivery polish

- Custom transparent-PNG cursor artwork with normalized hotspot correction, project-package asset copying and smoke-verified export rendering
- Shared-composition batch export through the UI (`MP4+HEVC`) and MCP `export_batch` with MP4/HEVC/ProRes/GIF support
- Smart vertical reframing for landscape recordings exported to 9:16: full-height crop, cursor/action-follow horizontal panning and coordinate-correct cursor/mask/zoom/annotation rendering
- Detailed operator manual covering permissions, recording, timeline editing, cursor/zooms, annotations, export recipes, batch delivery, automation and troubleshooting
- Export frame-rate support corrected down to 10 fps; explicit 20 fps output is now honored exactly
- Unsaved-project discard confirmation, launch TCC-noise reduction, custom-cursor clear status, export-row layout and inspector numeric formatting polish
- Smoke coverage expanded to 114 MCP tools, smart vertical frame dimensions, custom cursor pixels and batch codecs/dimensions

## 0.2.0 — competitor-parity capture/render/export update

- Shot-planner automatic zooms with opening/closing wide beats, click/typing/dwell/scroll interests, merge/minimum-hold logic, logarithmic transitions and cursor-follow dead zones
- Offline cursor smoothing, global cursor scale, 8 cursor styles, idle hiding, dynamic motion tilt and configurable click effects
- Text, arrow and spotlight annotations with timing, fades, editable geometry and MCP automation
- Capture frame-rate, resolution-scale, codec, quality, countdown and timed-recording controls
- Custom AVAssetReader/AVAssetWriter export pipeline with concurrent audio/video pumps, hardware-encoder acceleration, explicit bitrate/keyframe/frame-rate controls and compatibility fallback
- Aspect-ratio/resolution-tier output sizing, bitrate/file-size estimation, chapter sidecars and improved GIF scaling/palette controls
- Static backdrop/shadow/device-frame caching and playback-event caching for faster frame composition
- Expanded smoke verification for automatic zooms, annotations, export estimates, composed frames and chapter sidecars


## 0.1.0 — initial public open-source release

- Native Swift/SwiftUI recorder/editor implementation
- Display/window/area capture with pause/resume and fragmented crash recovery
- Cursor/keyboard interaction capture and automatic zoom generation
- Multi-clip timeline editing and deterministic Core Image compositing
- Camera layouts, Vision face framing and person-cutout rendering
- Whisper.cpp/native Speech transcription, captions and SRT export
- OCR search and sensitive-data masks
- Audio mixing, voiceover/music tracks and FFmpeg enhancement
- MP4/HEVC/ProRes/GIF export
- `.openstudio` portable project packages
- Local-network and self-hosted sharing/preset synchronization
- 108-tool MCP/agent automation surface
- Reproducible smoke test and public documentation
