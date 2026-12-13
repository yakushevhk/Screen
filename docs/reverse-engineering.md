# Reverse-engineering notes

This document summarizes the independent analysis that informed Open Studio Native. It is included for interoperability research and transparency. The repository does not redistribute proprietary binaries, source code or assets.

## Methodology

The original macOS application was inspected only as a user-installed binary/package using static and runtime analysis techniques:

- public bundle structure and dependency inventory
- embedded source-map/string metadata
- V8 bytecode-cache inspection with REA tools
- Swift symbol demangling
- file-format strings and package-structure clues
- accessibility/runtime UI surface inspection
- MCP tool-name extraction
- behavior comparison through local implementation experiments

No proprietary implementation code or asset set is copied into this repository.

## High-level findings

The original product is best understood as:

1. an Electron/Chromium editor shell,
2. a native Swift performance/media helper,
3. shared-memory/GPU frame transport between them,
4. AVFoundation/VideoToolbox/ScreenCaptureKit for recording and encoding,
5. Vision/Speech/Core ML-style system frameworks for intelligence features.

This is why a fully native Swift rewrite is technically feasible: the difficult platform work is already native on macOS, while Electron primarily supplies UI and workflow orchestration.

## Original feature surface reconstructed

- display/window/area recording
- camera, microphone and system audio
- speaker notes/teleprompter, markers, pause/resume/restart/cancel and recovery
- cursor/keyboard capture and automatic zoom generation
- multi-slice timeline editing and speed-aware timing
- camera overlay/fullscreen/cutout/split layouts
- face tracking, person matte and camera delay measurement
- transcript/captions/edit-by-transcript/filler and pause removal
- OCR search and sensitive-data masks
- MP4/HEVC/ProRes/GIF export, presets, project packages and sharing
- MCP/agent automation

## MCP surface comparison

`analysis/mcp-tool-scan.txt` preserves the 78 exact original tool names found during analysis. The open implementation exposes 118 tools and the smoke test verifies zero missing exact names.

Electron-specific operations cannot have identical implementation semantics in a native app; those tools return explicit unsupported errors rather than pretending to manipulate a DOM that does not exist.

## Independence / clean-room boundary

Open Studio Native uses the feature/architecture knowledge above to implement original open-source code against public Apple/open-source APIs. It does not include:

- original JavaScript/Electron bundles
- original Swift helper binaries or symbols as implementation source
- original UI artwork, cursors, device frames, backgrounds, fonts or presets
- original project/package binary compatibility code

The `.openstudio` package format is an open original format.
