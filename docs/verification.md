# Verification and parity matrix

## Reproducible smoke test

```bash
python3 Scripts/smoke_test.py
```

Current validation coverage:

```text
capture-drawing-converter ok
click-sound-styles ok (8 synthesized styles non-silent/distinct)
narration-activity-detection ok (active burst found, silence rejected)
mcp-surface ok (123 tools, 0 missing of 78)
camera-sync ok (audiovisual-transient, offset 0.292s)
accessibility-probe ok (trusted=True, graceful metadata fallback)
semantic-hover ok (control-shaped component, center/confidence metadata)
project-package ok
automatic-zoom-planner ok
annotations/cursor-style-library ok
timeline-mutations ok (split, reorder, interior/boundary overlay attachment, undo/redo)
smart-pause-tightening ok (2 silences removed into conservative padded cuts, captions remapped)
ocr-search ok (3 matches)
playback-frame ok
title-cards ok (lower-third persisted and rendered)
cursor-spotlight ok (corner dimming verified)
visual-click-effects ok (9 styles rendered distinctly)
clip-transition ok (dip-to-black boundary dimming verified)
overlapping-crossfade/per-edge transitions ok (two-lane blend, equal-power audio, ripple-sync, undo/redo, custom overlap, per-edge flash/inherit, batch reset)
device-frame-motion ok (orbit transform changed composed frame)
perspective-device-frame ok (macBook, rotation/yaw/pitch)
stock-backgrounds ok (6 procedural styles rendered distinct frames)
visual-presets ok (6 coordinated original looks rendered distinctly)
smart-vertical-reframe ok (720x1280, cursor-follow crop)
export-settings/estimate ok
export ok (3.00s media, 5.3s render, 1280x720 h264)
audio-ducking/automation ok (voiceover activity lowered music, keyframes persisted/rendered)
audio-mastering ok (loudness raised measured program level, noise-reduction chain accepted)
chapter-sidecar ok
custom-cursor ok (packaged asset rendered)
click-sound-pack ok (custom sample packaged/mixed)
perspective-device-export ok (MacBook rotated in real export)
batch-export ok (mp4+hevc+webm+apng, shared delivery master)
webm-audio-mastering ok (Opus preserved after final mastering pass)
x264-two-pass ok (manual bitrate, software encode)
project-archive ok
self-hosted-share/preset-sync ok
direct-share-destinations ok (multipart webhook + executable plugin)
SMOKE TEST PASSED
```

GitHub Actions runs the same build + smoke test on pushes and pull requests.

## Native end-to-end UI probe

`Scripts/ui_probe.py` builds a real CGEvent/Accessibility harness, launches the signed-local app on a macOS window server and drives the actual controls rather than calling MCP state mutations. It is intentionally strict about physical input: an AXPress fallback is treated as a failure.

Coverage includes playback click/Space/slider/frame stepping, native menu commands and Preview Focus hotkeys, split/heal, context-menu duplicate/delete, clip edge trims, physical body-drag reordering, direct zoom-lane move/edge resize, layer creation through camera/mask/caption/keys/title/callout/arrow/spotlight controls, lower-rail scrolling, save-overwrite, recording mode segmented controls, speaker-notes checkbox/text focus behavior, timeline magnification controls/hotkeys, `⌘B` split and undo/redo shortcuts, inspector scrolling, physical export-format picker navigation with codec-specific WebM controls, toolbar export through the save panel, ScreenCaptureKit recording start/pause/resume/marker/stop/import, physical drawing-tool toggles in the floating capture HUD, compact 980×640 and intermediate 1180×720 adaptive layouts, and the empty-project state. External window captures verify that real video pixels are present even though AVPlayer layers are omitted by `NSView.cacheDisplay`.

Latest macOS 15 Intel-runner result: **53 passed physical assertions, 0 Accessibility AXPress fallbacks, 0 input retries and 0 deferred failures**. The exported fixture is a valid 10s H.264 MP4 and the round-trip capture is a valid 1920×1080 H.264/AAC QuickTime file. No `OpenStudioNative` crash report was produced; the only runner diagnostics were first-party QuickLook thumbnail-extension aborts inside Apple's virtualized Metal/VideoToolbox stack when Finder thumbnailed media.

## Manual verification performed during development

| Area | Result |
| --- | --- |
| Optimized build | passes |
| Display capture | valid H.264 video; system audio AAC verified |
| Window capture | valid capture at target window dimensions |
| Area capture | valid cropped capture dimensions |
| Pause/resume | paused wall time excluded from output |
| Crash recovery | killed capture process leaves readable fragmented media |
| Floating controls/editor exclusion | controls/editor absent from captured frame |
| Interaction capture | mouse/key/marker events captured through CGEvent tap in MCP/UI harness tests |
| Accessibility semantic capture | real Finder/menu capture verified interactive parent role/title/frame telemetry for buttons/menu items/radio controls, duplicate suppression, invisible recorder-chrome exclusion, semantic automatic-zoom alignment and graceful Input-Monitoring-only fallback without permission-modal contamination |
| End-to-end MCP | moving-screen record → sidecar import → automatic zoom → export succeeds |
| UI inspector | project opens; recording/zoom/cursor/annotation/export controls verified; 720p→1080p estimate updates to 1920×1080; export action rows fit |
| Custom cursor UI/package | picker, hotspot sliders, clear status, package copy/reopen and exported-pixel rendering verified |
| Batch export UI | disabled when empty, enabled after project load, produces valid H.264+HEVC outputs and chapter sidecars |
| Smart vertical playback | exported 9:16 video visibly pans across left/right action regions in QuickTime |
| Data-loss guard | fresh empty launch has no false prompt; real edits trigger discard confirmation and Cancel preserves the project |
| Export frame rate | explicit 20 fps export verified as `20/1`, 160 frames over 8 s |
| Camera composition | synthetic second-video-track overlay/split/cutout exports succeed |
| Camera sync | synthetic clap/flash transient detection produces expected sub-second offset |
| Transcription | whisper.cpp produces word-level English transcript and SRT |
| OCR | timestamp/text search finds matching frames |
| LUT | `.cube` grading visibly changes exported video content |
| Packages | media/metadata/thumbnail/interactions/LUT assets round-trip |
| GIF/MP4/MOV/WebM/APNG/SRT | export paths exercised |
| Capture-time drawing | live pen/rectangle/arrow/privacy/spotlight feedback, undo, click-through inactive mode, clear and editable timeline conversion verified in real captures |
| Motion/stock pack UI | Float/Orbit controls, conditional sliders, Neon/Paper visual application and the eight-style click sound menu manually verified without layout defects |
| Clip transitions | Cut/Dip/Flash/Blur controls and visible Flash boundary rendering manually verified; dip-to-black dimming smoke-verified |
| True overlapping crossfade | real Big Buck Bunny two-clip project manually verified through picker/slider persistence, shortened timeline, visible midpoint blend in preview/export, continuous audio, undo/redo, legacy Dip reset and overlap-aware export duration; smoke validates red/blue midpoint blending, equal-power audio levels, overlay ripple-sync, undo/redo, custom per-boundary persistence and export duration |
| Per-boundary overlap editing | Clip inspector **Overlap next** manually verified on real footage: custom values survive unrelated edits, project-wide duration normalization is intentional, project-wide/per-boundary drags are undo/redoable as single structural gestures, and a zoom shifted by exactly the measured overlap delta (0.601293s) at gesture end |
| Per-boundary transition types | Clip inspector **Transition next** manually verified on real Big Buck Bunny footage: independent crossfade drag 0.50→1.12s shortened 0:12→0:11→0:10 and undo/redoed as one gesture; Flash cleared overlap/restored 0:12, survived unrelated padding edit, did not rewrite project-wide Cut default, and **Use project transition** removed override keys; MCP smoke validates per-edge flash/inherit persistence and batch reset |
| Release-candidate regression | launch/open, inspector navigation, timeline split/undo/redo, automatic zoom, cursor/canvas/annotation/mask/export/share controls, save/reopen, real MP4 export and short capture manually verified; Save overwrite and automatic-zoom preservation defects found then fixed/retested |
| Timeline snapping | trim-edge snapping to zoom boundaries/playhead, escape behavior, release clearing and undo manually verified; initial hidden-guide visual defect fixed and halo retested |
| Direct timeline drag reordering | real Big Buck Bunny three-clip project manually verified: body drag follows clip with insertion guide, drop reordered `04-07 | 11-14 | 23-28` to `11-14 | 04-07 | 23-28`, undo/redo restored/reapplied order, no scrub during clip drags, empty-background scrub still works, center drags reorder while 24px near-edge hit zones trim; exact left/right trim mutations verified after fixing the parent-scrub and child-priority gesture conflicts; playback-timed overlays are source-scene-remapped across reorder in smoke and manual UI, including exact boundary case zoom 0–2.5 → 3.0–5.5 after moving a 2.5s clip behind a 3.0s clip |
| Timeline magnification | real Big Buck Bunny three-clip project manually verified: header fits with numeric `1.0×` readout, `⌘+`/`⌘-` step exactly through 1.35× factors (four steps to `3.3×` and back), horizontal scrolling preserves magnified scale (30px end-edge drag trimmed 0.2366s at ≈126.8px/s versus ≈126.5px/s theoretical), trailing runway exposes the final 24px trim zone, magnified body reorder still aligns and layout fully recovers at `1.0×` |
| Editing hotkeys | `⌘S` regression found during magnification QA was fixed by aligning the fallback split shortcut to key code `B`; manually retested on real footage so `⌘S` saves without splitting, `⌘B` splits exactly once at the playhead, saved JSON persists the exact 2.0s boundary, and magnification shortcuts continue to work |
| Timeline context menus | real Big Buck Bunny project manually verified: exact pointer split landed within ≈2px/0.05s of the click and undo/redoed cleanly; split-at-playhead is enabled only inside the right-clicked clip; move/heal/delete actions behave correctly; transition submenu checkmarks effective state, applies only to that boundary and resets to project inheritance; open-hand/resize cursor affordances verified in cursor-inclusive captures |
| Keyboard editing and text safety | dedicated Timeline menu commands/shortcuts and disabled states manually verified; context menu and `⌘⌥←`/`⌘⌥→` move exactly one position without double-triggering; spaces/arrows/Delete inside teleprompter text edit text only without toggling playback, moving the playhead or deleting clips |
| Composition swap stability | scrubless structural-edit regression manually verified on real footage across repeated split/heal/reorder/undo mutations: zero black flashes, temporary cover renders the correct post-edit target frame within ≈0.3s, cover clears to live video and near-end split/heal remains correct |
| Direct overlay lane manipulation | real Big Buck Bunny rich-overlay project manually verified: stable global-coordinate body drag improved measured tracking to 0.981× expected (mid-drag 1.027×) after fixing an undershoot defect; camera/caption/cursor body drags preserve exact durations, edge resizing tracks within ≈0.03s, unrelated lanes remain byte-identical, one `⌘Z` checkpoint reverts a complete gesture and redo works |
| Overlay lane layout/snapping | all five zoom/camera/mask/caption/cursor rows pixel-verified fully inside a correctly coupled timeline container with bottom margin; mask/caption/cursor snap exactly to shared boundaries (0.0s diff), yellow guide confirmed in a mid-drag screenshot while held, no stuck cursor, save/reopen positions exact and fresh project open has no false dirty prompt |
| Overlay inspector reveal | tapping caption/cursor lane pills scrolls the inspector to the matching editing section with values synchronized to the dragged JSON timings; final compact-layout rebuild re-verified preview fit, five-row containment and caption navigation |
| Visual presets | all 12 picker entries manually inspected; Paper Docs/Neon Launch/Orbit Launch applied and reset behavior verified; smoke captures six new coordinated preset frames distinctly |
| Visual click effects/live settings | nine picker entries manually inspected; Burst/Square/halo color now update already-open previews after the centralized settings invalidation fix; smoke renders all nine styles distinctly over controlled telemetry |
| 0.5.0 release-candidate regression | launch/import, inspector navigation, timeline split/undo/redo/trim, preset apply/reset, title-card editing, audio persistence, save overwrite/reopen, automatic zoom and real MP4 export manually verified; stale deleted-title preview defect found then fixed/retested |
| 0.6.0 release-candidate regression | real Big Buck Bunny project manually verified through launch/open, inspector navigation, presets, timeline split/trim/undo/redo, automatic zoom, nine click effects, mask/annotation/caption/title editing, audio/pause controls, save overwrite/reopen persistence and real H.264/AAC MP4 export; no reproducible release-blocking defect found |
| Audio mastering UI | conditional controls, save/reopen persistence and real MP4 export manually verified; measured export loudness matched the configured target within ≈0.02 LUFS in the manual QA fixture |
| Smart pause tightening | controlled 4s audio fixture manually verified: sliders visible/interactable, default tightening reported 2 pauses/3.0s removed into 3 conservative clips, saved source ranges matched expectations, Undo restored original clip |
| Export cancellation | real Big Buck Bunny 28s project manually verified: x264 two-pass 1080p upscale export cancelled at 72% nonzero progress — status transitions "Cancelling export…" → "Export canceled.", no modal error, partial output file removed, no orphaned FFmpeg process; control hardware export immediately after completed a valid 28.02s H.264/AAC file. Note: short/small exports can finish in seconds before cancellation is practically reachable |
| Recording recovery hardening | interrupted-recording metadata pointing at a valid capture shows the recovery control, recovery imports the media and deletes the metadata, no repeat prompt on relaunch; metadata pointing at a ≤1 KB partial is correctly ignored; recovery regression suite passed on relaunch both ways |
| Recording input warnings | real screen recording on this VM (no audio input hardware) verified end-to-end: starts, stops, imports successfully; the floating HUD shows the yellow warning row "Microphone device was not found; recording continues without it." even with the editor hidden, and warnings clear when recording stops |
| Smoke-suite temp hygiene | 66 accumulated `openstudio-smoke-*` workdirs (≈75–93 MB each) manually reproduced then reclaimed; successful runs now self-clean by default while failures preserve their workdir for diagnosis |
| Dense-timeline performance | MCP-driven benchmark on real Big Buck Bunny media: 20-clip/20-zoom project — project create 0.13s, splits ≈0.05s avg, zoom insert ≈0.05s avg, composition-invalidating trim 0.13s, playback frame render 0.26s, full 720p export ≈9× realtime (2.97s for 28s); no long-timeline bottleneck requiring architectural change |
| Final adversarial regression | broad manual sweep on real Big Buck Bunny media: launch/import/timeline/overlay/inspector/playback/save-reopen/export/share/recording all exercised. Four defects found and all fixed then re-verified: export save panel defaulting inside the project bundle (now defaults beside it, filename-only export verified landing in `/tmp`), magnified clip filmstrips painting outside the timeline container (height math corrected, clips pixel-verified row-aligned at 2.5× across scroll positions), Open/Import confusion with raw JSON errors (video now routes to the importer, invalid files get plain-language errors, validation precedes the discard prompt), missing manual mask creation (Add mask button verified live with blackout rendering). No remaining reproducible defect |
| Final polish round | click-to-seek verified proportional within clip bodies without gesture conflicts; untouched 30s playthrough never stalls and playback continues uninterrupted through edit-triggered composition refreshes; keys overlay ASCII persistence exact in project.json (Unicode failure proven to be a test-harness input artifact); line annotations render in paused frames after seeking; manual caption addition renders immediately via auto-enable; lower-third template switching applies default position while preserving custom X/Y; dip-to-black export rendering re-verified with luma measurements centered exactly on the boundary (earlier negative result was a stale-binary artifact); end-of-playback transport state fix verified (play icon after natural end, first click not eaten); native player chrome removal verified (no duplicate overlay on hover, scrub precision exact, resize scaling correct) |
| Sparse VFR capture | ScreenCaptureKit delivers frames only when screen content changes: low-motion recordings legitimately contain few frames with inflated nominal fps metadata, while frame timestamps and stream durations remain internally consistent and exports resample correctly; verified as inherent capture behavior rather than corruption |
| Perspective device mockup | rotated/yawed MacBook playback frame and exported video verified through the real composition pipeline; manual UI verified conditional sliders and debounced live preview refresh |
| Sharing | local HTTP, token-authenticated self-hosted upload/download, multipart webhook direct share and executable plugin upload verified; destination/plugin rows and keychain-token prompt flow manually checked |

## Feature parity matrix

| Product area | Status |
| --- | --- |
| Display/window/area capture | implemented and locally verified |
| Camera/microphone capture | implemented; needs physical-hardware validation |
| System audio | implemented and verified |
| Pause/resume/restart/cancel/recovery | implemented and verified |
| Countdown/teleprompter/floating controls | implemented |
| Hide editor/Dock icon/desktop content | implemented |
| Multi-clip editing/speed/volume/fades/transitions | implemented; true structural overlapping crossfades with reusable video/audio lanes, equal-power audio, per-boundary controls, overlap-aware timing and legacy cut/dip/flash/blur effects smoke/manual-verified |
| Direct overlay timing manipulation | zoom/camera/mask/caption/cursor lane body dragging and edge resizing implemented with spatial snapping, one-to-one magnified pointer tracking, live composition updates, inspector reveal navigation, single-gesture undo checkpoints and manual save/reopen validation |
| Cursor capture/smoothing/scaling/tilt/idle hiding/40 styles/custom PNG artwork/hotspots/click effects/halo/spotlight | implemented; all 40 styles render-validated, hotspot-aware positioning implemented; spotlight smoke-verified by corner dimming and halo manually verified |
| Automatic zooms | shot planner implemented with click/typing/dwell/scroll + accessibility-semantic control metadata/pixel-control fallback analysis, wide opening/closing beats, merge/minimum-hold and cursor-follow dead zones |
| Camera overlay/fullscreen/split/cutout | implemented; synthetic render verified |
| Face-aware camera framing | implemented through Vision |
| Lip-sync delay | audiovisual transient detection + track-start fallback |
| Transcription/captions/SRT | implemented; word-level Whisper path verified |
| OCR/privacy masks | implemented and smoke-tested |
| Audio mix/voiceover/music/enhancement | implemented; configurable loudness normalization/noise reduction smoke-verified by measured program-level increase and WebM Opus preservation; adaptive narration detection, automatic music ducking and persisted editable volume keyframes smoke-verified by measured export-level drops; manual UI validation on real Big Buck Bunny confirmed control layout, slider editing, save/reopen persistence, remove/clear undo/redo and playhead-preserving undo; physical hardware input pending validation |
| Smart silence/dead-time removal | configurable FFmpeg silence threshold/minimum-duration/padding; undoable conservative source-time cuts, synchronized caption remapping, UI/MCP controls and smoke/manual validation implemented |
| MP4/HEVC/ProRes/GIF/WebM/APNG/SRT | implemented with custom writer, explicit quality controls, estimates, hardware acceleration, true two-pass x264 and shared-composition/shared-master batch export; batch smoke validates h264/hevc/vp9/apng streams |
| Device frames/backgrounds/LUTs/presets | implemented, including perspective rotation/yaw/pitch plus float/orbit motion device mockups verified in playback-frame and real export paths; six additional procedural stock backdrops render-validated as distinct frames; six new coordinated one-click looks render-validated as distinct frames |
| Package/archive/copy | implemented and smoke-tested |
| Local/self-hosted share links | implemented and smoke-tested |
| Team/custom presets | local + self-hosted sync implemented |
| Shape/freehand annotations | text/arrow/line/rectangle/ellipse/freehand/spotlight persistence and composed rendering smoke-tested |
| Branded title cards | intro/lower-third/outro UI, template/accent/subtitle/dim editing, preview rendering, save/reopen persistence and lower-third smoke rendering verified |
| Push-to-talk | implemented for microphone capture through real-time key-state sample gating; physical microphone validation still required |
| Capture-time drawing/privacy | pen/rectangle/arrow/privacy/spotlight controls implemented as editable telemetry; pure converter runtime-tested; live capture manually verified after normal macOS Screen Recording permission grant; capture-time text input/commit/Escape-cancel/tool-switch lifecycle, editable conversion and export rendering manually verified after first-mouse/focus fixes |
| Smart vertical reframing | implemented; 720×1280 smoke frame and left/right action-focus crops visually verified |
| Direct-share destinations | user-level multipart webhooks, Keychain token storage and executable upload plugins implemented; multipart payload/header/response parsing and plugin copy verified in smoke test |
| MCP exact-name surface | 78/78 represented; 123 total tools |

## Honest limitations

1. The VM used for development exposes no camera or microphone input devices, so those hardware paths need validation on a physical Mac.
2. Managed proprietary cloud accounts/team administration are outside scope; the replacement is self-hosted.
3. `.openstudio` does not import proprietary `.screenstudio` binary packages.
4. Accessibility-semantic hover capture is implemented when permission and application accessibility trees permit; the fallback uses control-shaped connected components and confidence metadata, which remains approximate for inaccessible/custom-drawn UI.
5. Electron DOM QA operations cannot apply to a native app.
6. Commercial-level asset breadth can always grow, but the built-in resolution-independent procedural backdrop/sound pack and deterministic device-frame motion are implemented and verified.
7. Push-to-talk still needs physical-microphone validation because the VM lacks input hardware. Rebuilt locally signed binaries can make macOS show the Screen Recording permission prompt again; that is normal TCC behavior, not a product regression. Live capture-time drawing and perspective mockups have been validated on this VM; orbit-camera animation and the first procedural stock asset pack are implemented; broader asset breadth remains a continuous open-source expansion area.
