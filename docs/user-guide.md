# Open Studio Native user guide

This guide is the practical operator manual for the complete record → edit → polish → export workflow. It assumes the app was built with `./build.sh` and opened with `open OpenStudioNative.app`.

## 1. First-run permissions

Open Studio Native uses only local macOS APIs and optional open-source command-line tools.

1. Launch the app once.
2. Open the Recording inspector and start a short test recording.
3. Grant **Screen Recording** when macOS asks.
4. Grant **Input Monitoring** when macOS asks; this permission is required for cursor movement, clicks, scrolling and keyboard overlays.
5. Grant **Microphone** or **Camera** only if those inputs are enabled.

macOS attaches these permissions to the app's signing identity. If you rebuild or move the app and permissions stop working, remove the old entry in System Settings → Privacy & Security and grant it again. The Recording inspector includes direct **Screen**, **Input** and **Accessibility** settings buttons so the correct pane is one click away. Input Monitoring is what permits ordinary cursor/click/keyboard event capture; Accessibility is the separate permission used for semantic control metadata. Capture-time drawing cannot be fully validated without a working Screen Recording grant.

## 2. Recording workflow

The Recording inspector controls capture before the recording starts.

- **Source**: display, window or manually selected area.
- **Inputs**: screen, microphone, system audio and camera can be controlled independently.
- **Cursor**: keep the operating-system cursor hidden when you want the editor's re-rendered cursor to be the only cursor.
- **Quality**: choose capture frame rate, resolution scale, H.264/HEVC codec and quality. Use HEVC + high quality for detailed UI capture; use draft/medium for long recordings.
- **Push-to-talk**: when enabled, microphone samples are written only while the selected key (Right Option, Left Option or Space) is physically held. System audio is not affected. Validate the chosen key on your physical Mac before an important recording.
- **Capture-time drawing**: the floating controls include pen, rectangle, arrow, text, privacy-blur and spotlight tools. Drawing mode intentionally intercepts mouse input while active; toggle the tool off to continue normal clicking. Completed drawings remain visible as presenter feedback and are stored as editable freehand/shape annotations or blur masks when the recording is imported. Use undo to remove the last stroke/shape or trash to close/clear active capture drawings.

For capture-time text, choose **Text**, click where the note belongs, type into the on-screen field and press **Enter**. The note is stored as editable text-annotation telemetry rather than rasterized ink. Press **Escape** to cancel; while the field is active, typed characters are suppressed from keyboard-overlay/typing telemetry so annotation entry does not create false typing activity.

### Semantic UI metadata

Keep **Semantic UI metadata** enabled when recording product walkthroughs. With macOS Accessibility permission, Open Studio Native hit-tests the real control under the pointer a few times per second and stores its role, title and normalized frame in interaction telemetry. Buttons, links, tabs, checkboxes, menus and text fields therefore become precise automatic-zoom interests even when their visual hover effect is subtle or invisible. Moving over label text inside a button resolves to the parent control rather than merely the text node.

This metadata is additive and backward compatible. If Accessibility permission is denied or an application does not expose a usable accessibility tree, recording still works and automatic zoom falls back to the existing Vision/pixel-change hover analysis. Use the Recording inspector's **Enable Accessibility access** button before recording; the app intentionally does not open that permission modal during capture startup because the modal itself would contaminate the take. After enabling the exact `OpenStudioNative` entry in System Settings → Privacy & Security → Accessibility, relaunch the app if macOS does not apply the grant immediately. Open Studio Native excludes its own floating recorder controls because those controls are not part of the captured video. Element titles are stored in the project/interaction JSON just like the visible screen content, so treat project packages as sensitive when demonstrating private applications.
- **Countdown and timed stop**: useful for unattended or carefully staged recordings.
- **Hide editor while recording**: enabled by default. When disabled, the titled main editor window can be included in the recording while floating controls, speaker notes and drawing overlays remain excluded as presenter interface.
- **Speaker notes**: floating notes remain visible to the presenter without being baked into the recording.
- **Pause/resume**: pause for setup or private actions, then continue into the same timeline.
- **Marker**: drop markers while recording; export writes them as a portable `.chapters.txt` sidecar.

### Recording reliability and recovery

Recording startup performs several safety checks so a long take does not fail silently:

- Microphone/camera permission is requested **before** the countdown, so the privacy modal never contaminates the recording. If permission is denied or no device exists, recording continues without that input and the floating control panel shows an explicit yellow warning row — this warning lives in the floating HUD because the editor window (and its status line) is usually hidden during capture.
- If the target volume has under 500 MB free, recording refuses to start with a clear error instead of dying mid-take.
- Capture files use millisecond timestamps, so a failed or canceled take restarted within the same second never collides with the previous file.
- If ScreenCaptureKit stops the stream on its own (for example when a captured window disappears), the app surfaces the error and tells you to press Stop to keep the partial capture.
- Recordings are written as fragmented `.mov` files. If the app crashes or the Mac loses power, the next launch detects the interrupted capture and offers **Recover interrupted recording** in the Recording inspector. Tiny truncated files (≤1 KB) are ignored because they contain no usable media.

Best practice: record a 5–10 second test first, import it, export one frame, and only then record the final take. This catches permission and source-selection problems before a long capture.

## 3. Importing and project packages

Open Studio Native saves `.openstudio` packages. A package contains:

- `project.json` — timeline, settings, zooms, annotations and editor state
- `media/` — copied media and custom assets
- `interactions.json` — cursor/click/keyboard telemetry sidecar
- `metadata.json` — quick package metadata
- `thumbnail.png` — project browser thumbnail

Save overwrites the currently open package; use **File → Save Project As…** only when intentionally creating a copy. Saving is atomic — a crash or power loss mid-save cannot truncate a previously valid project. Open Studio Native deliberately does **not** silently autosave over your file: experimentation in an opened project must never destroy the last intentionally saved state. Instead the app tracks unsaved changes and confirms before closing/discarding, while interrupted recordings are protected separately by crash recovery (see §2). Packages are portable inside the app: media, backgrounds, LUTs and custom cursor artwork are copied into `media/` and re-resolved when the project is opened elsewhere. The format is open and documented in [project-format.md](project-format.md); it is not binary-compatible with proprietary `.screenstudio` files.

## 4. Timeline editing

![Timeline magnification on open Big Buck Bunny footage](../assets/screenshots/timeline-magnification.png)

Use the timeline magnification slider/buttons or `⌘+` / `⌘-` to zoom editing coordinates from `1.0×` to `8.0×`; long projects scroll horizontally rather than becoming illegibly compressed. Scrubbing, trim handles, drag-reorder and guides all use the magnified mapping. While magnified, extra trailing runway keeps the final edge reachable instead of clipping it against the viewport.

Drag the left/right edge of a clip to trim it. Edges snap within a small spatial threshold to the playhead, zoom boundaries and capture markers; a white alignment guide appears while the snap is active. Drag farther to move past the snap zone.

The timeline is clip-based rather than destructive.

- Trim clip edges to remove dead time.
- Split at the playhead, delete mistakes, reorder segments and heal adjacent compatible segments. Drag the body of a clip horizontally to reorder it directly: the clip follows the pointer, a white insertion guide marks the target edge, and the whole gesture is one undoable edit. Zooms/captions/callouts are remapped with their source scene so they do not land on the wrong footage after reordering. Empty timeline background still scrubs the playhead; edge strips remain reserved for trimming.
- Change speed for slow-motion or fast-forward sections.
- Set clip volume plus fade in/out.
- Use undo/redo freely; project mutations are checkpointed.
- Add music and voiceover as independent audio segments.

When cursor telemetry exists, it is stored as timecoded source events and remapped through cuts/speed changes. This is why cursor zooms and click effects remain aligned after editing.

![Timeline clip context menu on open Big Buck Bunny footage](../assets/screenshots/timeline-context-menu.png)

Right-click a clip for direct context actions: **Split at Pointer** uses the exact clicked position, **Split at Playhead** is enabled only while the playhead is inside that clip, duplicate/move/heal/delete commands operate on the clicked clip, and **Transition After Clip** shows a checkmark for the effective boundary treatment or resets it to project inheritance. Use **Timeline → Move Selected Clip Left/Right** or `⌘⌥←` / `⌘⌥→` for exact one-position reordering. Deleting a clip ripple-moves following overlays and the playhead; overlay ranges entirely inside the deleted scene are removed, while ranges crossing its boundary are shortened. Duplicating a clip performs the inverse insertion ripple.

The editor is adaptive down to a 980×640 window: below 1120 px the left rail becomes an icon-only command column with tooltips/accessibility labels, below 1240 px the inspector uses its compact width, and Preview Focus remains available when the composition needs the full window. Automation or repeated manual testing can preopen a package with `OpenStudioNative --open /path/to/project.openstudio`.

Keyboard editing is deliberately text-field-safe: `Space` plays/pauses, arrow keys frame-step, `Shift`+arrow keys step one second, `Delete` removes the selected clip, `⌘B` splits at the playhead, `⌘D` duplicates it, `⌘+`/`⌘-` magnify the timeline and `⌘Z`/`⇧⌘Z` undo/redo only when a text field is not editing. `⌘⌥F` toggles Preview Focus, hiding both editing panels so the composition and timeline use the full window width. Save remains standard `⌘S`; it is never intercepted by the split command.

![Direct overlay lane editing on open Big Buck Bunny footage](../assets/screenshots/timeline-overlay-lanes.png)

Overlay timing is directly editable in the timeline lanes:

- **Zoom**, **camera**, **mask**, **caption** and **cursor** pills each occupy their own compact row.
- Drag the body to move the complete range while preserving duration; drag either edge to resize it with a minimum-duration clamp.
- Body and edge drags use stable global pointer coordinates, so movement tracks the pointer one-to-one even while the pill itself moves. Timeline magnification therefore improves overlay precision exactly as it does for clips.
- Edges and moving ranges snap spatially to the playhead, clip boundaries and other overlay/title/annotation/shortcut/marker times; the white guide is visible while the mouse is held and disappears after the drop.
- A complete drag is one undo checkpoint rather than a stream of tiny undo states. Releasing the mouse refreshes the finished composition immediately while drag updates remain debounced enough to stay fluid.
- Click a pill to scroll the inspector to its editing section. Timing edits made in either place stay synchronized because both UI paths mutate the same project model.
- Overlay edits now refresh the live composition without requiring a separate Apply click. Opening a saved project does not count those live-update hooks as user edits, so a freshly opened project does not produce a false unsaved-changes prompt.

## 5. Canvas and device mockups

The canvas controls determine how the recording floats inside the final frame: padding, corner radius, shadow, background style/color/image, color LUT and optional device frame. Available frames include browser chrome, MacBook and iPhone styles.

When a device frame is enabled, three extra presentation controls are available:

- **Frame rotation** rolls the whole mockup like a presentation card.
- **Frame yaw** rotates the screen plane left/right in perspective.
- **Frame pitch** tilts the screen plane forward/backward in perspective.
- **Frame motion** adds deterministic Float or Orbit animation; amount controls subtlety and speed controls loop rate.

The transform is rendered by Core Image in the actual preview/export composition, not by a separate marketing-image path. Recording content, device frame, cursor, masks and annotations move together; captions and keyboard overlays remain stable interface-level overlays. Use the built-in **Presentation** visual preset as a starting point, then reduce yaw/pitch if the angled screen crops too aggressively. Large perspective values are cinematic but can make small UI text harder to read; for dense product demos use flat frames or subtle values such as rotation `-4…-8`, yaw `0.2…0.45` and pitch `0.1…0.25`.


### One-click visual presets

The Canvas preset picker contains twelve original coordinated looks. They intentionally adjust more than wallpaper: a preset can coordinate background style/colors, padding/radius/shadow, browser or device chrome, presentation motion, cursor scale/emphasis, click effect color/sound and clip-transition style. This mirrors the polished one-click workflow of commercial recorders while keeping every element editable afterward.

Built-in families include the original Studio/Clean/Social/Minimal/Presentation/Warm looks plus Paper Docs, Neon Launch, Forest Webinar, Mono Minimal, Waves Creator and Orbit Launch. Switching presets deterministically resets only this preset-owned visual subset; transcript, captions, masks, zooms, clips and export dimensions are not rewritten. Use **Save preset** after refining a built-in look if you want a reusable custom brand preset.

## 6. Cursor system

The cursor is not merely baked into the recording. It is captured as telemetry and re-rendered during preview/export.

Cursor controls include:

- 40 built-in vector styles
- custom PNG artwork with transparency
- normalized hotspot X/Y correction for custom artwork
- global and per-segment cursor scale
- offline non-causal smoothing
- velocity-based tilt
- hide-when-idle behavior
- persistent cursor emphasis: subtle halo or attention spotlight that dims outside the cursor region
- click press shrink, rings/pulses/dots and click sounds

![Cursor halo preview](../assets/screenshots/cursor-halo-preview.png)

### Procedural stock backdrops

The Backdrop menu includes open procedural studio assets generated at render time: Studio, Forest, Neon, Monochrome, Paper and Waves join the original Gradient/Grid/Aurora/Sunset/Ocean/Mesh styles. Because they are generated mathematically, they are resolution-independent, open-source and need no downloaded stock-art bundle.

Cursor **Spotlight** is useful for dense interfaces: it follows the smoothed cursor position and dims everything outside a configurable radius. **Halo** is a lighter colored glow for presentations where dimming the interface would be distracting.

Visual click effects offer nine original vector styles: **Ripple**, **Pulse**, **Press**, **Ring**, **Burst**, **Glow**, **Square**, **Double** and **Spark**. They are resolution-independent procedural overlays rather than copied stock assets, so they remain crisp at vertical, square and 4K output sizes. Ring/Double are restrained and product-demo friendly; Burst/Spark are high-energy social styles; Glow works well on dark canvas presets.

Click sounds can use eight built-in synthesized styles (**Soft**, **Tick**, **Pop**, **Wood**, **Bubble**, **Mechanical**, **Deep**, **Snap**) or a custom short audio sample. Custom samples are copied into the project package, so the edit remains portable. Use low volume for dense clicking; samples are mixed as separate aligned audio events rather than destructively changing microphone/system audio.

For a custom cursor, use a transparent PNG drawn around its logical click point. Choose **Cursor inspector → Custom cursor**, then adjust **Hotspot X/Y** until the visible artwork aligns with click effects. Hotspots are normalized (`0` = left/top edge, `1` = right/bottom edge). The asset is copied into the project package.

## 7. Automatic and manual zooms

Automatic zooms are generated by a deterministic shot planner, not by simply zooming every click.

The planner:

1. collects click, typing, dwell, scroll and control-shaped hover/pixel-change interests;
2. merges nearby interests into shots;
3. fits zoom depth to the spatial spread of the action;
4. uses a wide opening and closing beat;
5. avoids manual zoom overlaps and recording start/stop clicks;
6. gives automatic zooms logarithmic transition timing and optional follow-cursor movement.

Use **Zoom inspector → Generate automatic zooms** after editing. If regeneration finds no stronger replacement shots, existing automatic zooms are preserved rather than silently deleted. Adjust sensitivity and preferred depth before generation. Manual zooms remain available for deliberate emphasis. When Accessibility permission is granted, semantic hover analysis uses role/title/frame metadata exposed by macOS for the visible control under the pointer. Without that permission or in inaccessible/custom-drawn applications, the fallback uses compact connected pixel-change regions that look like control state changes.

Important controls:

- **Follow cursor** keeps action inside the frame without hard snapping.
- **Dead zone** prevents small hand movements from pulling the camera.
- **Stay inside recording** clamps the zoom window to source content.
- **Transition in/out** can be overridden per zoom; zero uses the automatic cinematic duration.

## 8. Branded title cards

Use **Title** in the left rail or the **Title cards** inspector for ready-made open-source branding templates:

- **Intro** — centered product/walkthrough card with dimmed backdrop and accent underline.
- **Lower third** — compact speaker/product label with an accent rail, title and subtitle.
- **Outro** — closing card timed near the end of the project.
- **Centered, minimal, glass and bold** — additional looks for chapter breaks and social edits.

Cards have editable start/end, position, scale, accent color and (for intro/outro) backdrop dimming. They remain vector-rendered overlay metadata in `.openstudio` packages rather than baked pixels, so they can be edited after recording and are composited identically in preview and export. Use **Apply title cards** after changing numeric/text fields.

## 9. Clip transitions, annotations and privacy

Multi-clip projects can use project-wide transitions from the Canvas inspector: **Cut**, **Crossfade overlap**, **Dip to black**, **Flash** or **Blur**, plus a duration control. Dip/flash/blur render symmetrically around each hard boundary in the same preview/export composition pipeline. Use short values (`0.2–0.45 s`) for product demos; longer blurs are better suited to chapter-like scene changes.

**Crossfade overlap is different: it is structural timeline editing, not a surface effect.** Selecting it writes an `overlapAfter` duration at each clip boundary.

- The outgoing and incoming clips are inserted on reusable parallel composition lanes and genuinely coexist during the overlap.
- The custom renderer linearly dissolves simultaneous video frames; audio uses equal-power ramps so loudness does not swell or collapse in the middle.
- The overlapped time is shared by both clips, so the total program becomes shorter by the overlap at each boundary.
- Values are clamped to the adjacent clip durations, and preview/export/MCP all use the same `TimelineMapper` arithmetic.
- The Clip inspector exposes **Transition next** plus a boundary duration control. A boundary can inherit the project default or use its own cut/dip/flash/blur/crossfade type and duration. Crossfade duration is stored structurally as `overlapAfter`; legacy dip/flash/blur durations remain non-structural boundary treatments. Unrelated edits preserve custom values; applying or changing the project-wide transition batch intentionally normalizes all boundaries again.
- Playback-time overlays are ripple-remapped when a project-wide or per-boundary overlap gesture finishes, so zooms/captions/cards remain attached to the following scene as well as possible. Inside an overlap two source times legitimately exist at once; overlay remapping prefers the incoming scene, while direct clip editing chooses the visually dominant side.
- Switching back to cut/dip/flash/blur clears the structural overlaps and restores the non-overlapped timeline.
- A drag of project Transition seconds or a boundary duration is undoable as one structural gesture rather than hundreds of slider ticks. Use **Use project transition** to remove a boundary override.

For the most predictable result, arrange clips first, apply crossfade, then make final frame-accurate overlay adjustments inside the transition region.

![Per-boundary transition controls on open Big Buck Bunny footage](../assets/screenshots/clip-transition-boundary-controls.png)

![True overlapping crossfade on open Big Buck Bunny footage](../assets/screenshots/clip-transition-crossfade.png)


Text, arrow, line, rectangle, ellipse, freehand and spotlight annotations live on the timeline.

- Text is useful for short callouts.
- Arrows and simple lines are vector-rendered and follow zoomed/cropped content.
- Rectangles and ellipses emphasize interface regions with translucent fills and crisp strokes.
- Freehand strokes can be drawn while recording and remain editable/non-destructive after import.
- Spotlight dims everything outside a rounded region.
- Timing fades prevent hard visual pops.
- Privacy masks can blur or pixelate sensitive regions and are attached to source coordinates.

Annotations and masks are transformed by the same content geometry as the recording, including smart vertical reframing.

## 10. Camera and audio polish

Camera layouts can be overlay, fullscreen, split, hidden or person cutout. Vision face detection biases the crop toward the presenter. Use split mode for sections where the presenter is the primary subject and overlay mode during product demonstration.

Audio tools include music/voiceover tracks, per-clip volume/fades, editable volume automation, automatic music ducking, waveform inspection and click sounds. Export finishing uses open-source FFmpeg filters: **Enhance voice/noise** applies conservative rumble/steady-noise cleanup and legacy −16 LUFS normalization, **Loudness normalization** exposes an explicit −24…−8 LUFS target, and **Noise reduction** adds a user-controlled frequency-domain noise-reduction pass. These filters are applied once to final delivery files; intermediate ProRes masters used by x264/WebM/APNG batch pipelines are intentionally left unprocessed so filters are never stacked twice. Hardware validation still depends on the host Mac because some virtual machines do not expose camera or microphone devices.

### Automatic music ducking and volume automation

Enable **Auto duck music** when a voiceover or narrated screen recording competes with a music bed. Open Studio builds a non-destructive gain curve in the actual AVFoundation composition rather than rendering a separate “ducked” copy of the music. Narration time comes from three additive sources:

1. explicit **voiceover** audio segments;
2. transcript timing when a transcript exists;
3. adaptive voice-activity analysis of mono microphone-like source tracks, which is how OpenStudio recordings normally store microphone audio separately from stereo system audio.

The voice-activity detector is deliberately conservative: it estimates the low-energy noise floor, treats sustained louder activity as narration, merges short sentence gaps and discards tiny clicks. It is not a cloud speech model and does not upload audio. Stereo system/music tracks are not used as narration evidence, but an imported mono video can still be treated as narration because that is usually a talking-head/product-demo source.

Ducking controls are musical rather than hidden constants:

- **Ducked level** is the relative music gain during narration (`0.2` means about one fifth of the normal music level).
- **Attack** controls how quickly music dips before/into speech.
- **Hold** keeps the bed down through short phrase endings instead of pumping.
- **Release** controls how smoothly music returns after narration.

Overlapping attack/release envelopes are merged so closely spaced phrases do not make the music pump up and down. Ducking affects only `music` audio segments; voiceover and recording audio remain authoritative.

Each music/voiceover segment also supports editable **volume points**. Use **Add volume point** at the playhead, then edit point time/gain in the inspector. Keyframe times are stored relative to the segment, so moving the segment's **Insert at** time does not detach the automation shape. Point gain multiplies the main **Volume** slider: use keyframes for shape and the slider as the overall trim. This is useful for manual fades, a quiet intro sting, or lowering a music bed in a section that automatic analysis cannot understand semantically. Automation and ducking are both persisted in `.openstudio` JSON and are honored by preview composition, MP4/HEVC/ProRes export, WebM delivery and shared batch masters.

### Smart pause and dead-time removal

**Tighten pauses** analyzes the source audio with FFmpeg `silencedetect` and turns long low-volume regions into non-destructive timeline cuts. It is designed for the common recording mistake pattern: setup time before speaking, long silent mouse movement, or trailing dead time after the final sentence.

The Audio inspector exposes three conservative controls before applying the operation:

- **Silence threshold dB** (`−60…−20`, default `−38`): lower values treat only near-digital silence as removable; higher values also remove quiet room tone. Start at the default rather than aggressively removing natural speech pauses.
- **Minimum pause** (`0.2…2s`, default `0.65s`): short dramatic pauses stay intact.
- **Padding** (`0…0.5s`, default `0.16s`): keeps a little breath/room context at both ends of speech so cuts do not sound clipped.

The operation preserves synchronization because it cuts source-time ranges rather than shifting audio independently. Captions are remapped through the resulting clips, cursor/click telemetry remains source-time based, and the change is checkpointed so Undo restores the untightened timeline. Clips are never allowed to become empty: if every candidate range would remove the whole movie, the original timeline is kept and the status reports that no removable pauses were found. Automation exposes the same behavior through `transcript_tighten_pauses` plus optional `thresholdDB`, `minimumDuration` and `padding` overrides.

## 11. Export workflow

The Export inspector exposes concrete output parameters:

- container/codec: MP4 H.264, HEVC, ProRes MOV, WebM/VP9+Opus, APNG and GIF
- aspect: source, 16:9, 4:3, 1:1, 4:5 and 9:16
- resolution: source, 720p, 1080p, 1440p or 4K
- frame rate, bitrate, audio bitrate and keyframe interval
- encoder choice: automatic/hardware VideoToolbox or true two-pass software x264
- hardware acceleration and fast-start/network optimization
- GIF loop behavior
- WebM quality through VP9 constant-quality encoding; APNG is lossless, loops and carries no audio
- chapter sidecar generation

Use the estimate row before export: it shows actual composed dimensions and approximate output size. Manual bitrate zero means the encoder uses the quality-based automatic bitrate model. Choose **x264 two-pass** for final H.264 delivery when compression efficiency matters more than speed; it renders a ProRes intermediate once and then runs FFmpeg/libx264 analysis + encode passes. Use hardware encoding for rapid iteration.

### Cancelling an export

While an export runs, the top bar shows live progress and a **Cancel** button. Cancellation is cooperative and thorough: the AVAssetWriter pipeline stops feeding samples, external FFmpeg passes (WebM, APNG, GIF and both x264 passes) are terminated rather than left running in the background, and the partial output file is removed. Cancellation is fastest on longer jobs — short exports may complete before the click registers, which is expected for a cooperative cancel. Batch export stops at the current file and does not start the remaining formats.

### Chapter sidecars

Markers are exported as `video-name.chapters.txt` in the common `MM:SS Marker N` text format. This is deliberately portable: chapter-track muxing differs across MP4/MOV tools and platforms, while the sidecar can be pasted into YouTube or converted by publishing automation.

### Batch export

Use **Batch MP4+HEVC** to choose a folder and produce both delivery files from one shared composition. This avoids rebuilding the timeline and render model for each codec. Automation can request any combination of MP4, HEVC, ProRes, WebM, APNG and GIF through `export_batch`.

GIF batch export uses the MP4 produced inside the same batch as its intermediate, avoiding a duplicate visual render. WebM and APNG share one rendered ProRes delivery master, so VP9/APNG compression does not repeat the Core Image visual render.

### Direct-share destinations and plugins

Open Studio supports three sharing layers:

1. **Local network links** require no external service and stop when the app/server process exits.
2. **Self-hosted sharing** uses `Scripts/share_server.py` for authenticated internet/team uploads and preset synchronization.
3. **Direct-share destinations** upload a finished export to user-configured webhook endpoints or trusted executable plugins.

A webhook destination stores only non-secret configuration in Application Support: name, endpoint, multipart file field, response URL JSON path, extra headers and enabled state. If the destination needs a bearer token, use the token prompt or `share_destination_configure`; the token is written to macOS Keychain and never to the project or destination JSON file.

Executable plugins live in `~/Library/Application Support/OpenStudioNative/SharePlugins`. They must already be executable and are invoked as:

```bash
plugin-path /path/to/exported-video.mp4
```

A plugin prints the resulting `https://` URL or a short status line to stdout. This is intentionally simple and open: teams can write S3, CDN, CMS or internal-automation uploaders in any language. Only install plugins you trust because they are arbitrary local executables. `Scripts/share_plugins/local_copy.py` is a working example and smoke-test fixture.

Automation tools: `share_destination_list`, `share_destination_configure`, `share_destination_remove` and `share_upload_destination`.

## 12. Smart vertical reframing

When the export aspect is vertical (`9:16`) and the source recording is landscape, **Smart vertical reframe** changes the export from a tiny letterboxed horizontal strip into a full-height social-video crop.

The renderer:

1. uses the vertical safe viewport as the visible crop;
2. scales the landscape source to fill that viewport;
3. follows cursor/action telemetry horizontally;
4. clamps the pan so the source never exposes empty edges;
5. keeps cursor, masks, zooms and annotations in the same transformed coordinate space.

Disable it when you want the traditional fit/letterboxed layout or when the recording is already vertical. For best results, enable cursor smoothing and avoid extremely large padding.

## 13. Recommended quality recipes

### Product demo for YouTube/website

- capture: 60 fps, HEVC, high quality
- export: 16:9, 1080p, 30 or 60 fps, H.264 high
- hardware acceleration: on
- cursor smoothing: 0.7–0.9
- automatic zoom preferred scale: 1.8–2.2

### Vertical social clip

- export: 9:16, 720p or 1080p, 30 fps, H.264/HEVC high
- smart vertical reframe: on
- padding: 32–64
- captions: on if narration exists
- cursor scale: 1.4–2.0

### Archival/master edit

- export: ProRes MOV, source aspect/resolution
- use this as a master, then create delivery files with batch export

### Lightweight preview GIF

- export: GIF, 15–20 fps, 720p short side
- quality: balanced/high; Studio is slower but cleaner
- keep duration short; GIF files grow quickly

## 14. Automation quick start

Run the agent/MCP server:

```bash
./OpenStudioNative.app/Contents/MacOS/OpenStudioNative --mcp
```

Python example:

```python
import sys
sys.path.insert(0, "Scripts")
from mcp_client import MCPClient

client = MCPClient()
client.tool("project_create_from_video", {
    "mediaPath": "/absolute/input.mp4",
    "projectPath": "/absolute/demo.openstudio",
})
client.tool("zoom_generate_automatic", {"projectPath": "/absolute/demo.openstudio"})
client.tool("project_config_update", {
    "projectPath": "/absolute/demo.openstudio",
    "exportAspectRatio": "9:16",
    "exportResolution": "720p",
    "exportSmartVerticalReframe": True,
})
client.tool("export_batch", {
    "projectPath": "/absolute/demo.openstudio",
    "outputDirectory": "/absolute/delivery",
    "baseName": "demo",
    "formats": ["mp4", "hevc"],
})
client.close()
```

The server exposes 123 tools. See [mcp.md](mcp.md) and [Scripts/mcp_client.py](../Scripts/mcp_client.py).

## 15. Verification workflow

Before distributing a build:

```bash
./build.sh
python3 Scripts/smoke_test.py
```

The smoke test validates capture-independent editor/export systems, exact MCP surface coverage, automatic zooms, annotations, custom cursor packaging/rendering, smart vertical output dimensions, batch MP4+HEVC export, chapter sidecars and self-hosted sharing. On physical hardware, additionally perform the manual checklist in [verification.md](verification.md): real display/window/area capture, microphone, camera, permissions, pause/resume and long recording stability.

## 16. Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Recording sheet does not capture | Screen Recording denied or stale signing identity | Re-grant permission; rebuild with stable identity |
| Cursor/keys missing | Input Monitoring denied | Grant permission, then restart app |
| No microphone/camera devices | VM or hardware does not expose devices | Test on a physical Mac |
| GIF/WebM/APNG export fails | `ffmpeg` missing | `brew install ffmpeg` |
| Whisper fallback missing | `whisper-cli` missing | `brew install whisper-cpp` or use native Speech |
| Exported vertical video looks letterboxed | Smart vertical reframe disabled | Enable it in Export inspector |
| Custom cursor click point is offset | Hotspot does not match artwork | Adjust Hotspot X/Y |
| Export is slow | Motion blur, high resolution, Studio GIF or software fallback | See [performance.md](performance.md) |
