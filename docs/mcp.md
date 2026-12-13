# MCP / agent interface

Run:

```bash
./OpenStudioNative.app/Contents/MacOS/OpenStudioNative --mcp
```

The server speaks JSON-RPC over stdio with `Content-Length` headers. A small dependency-free Python client is included at `Scripts/mcp_client.py`.

## Surface

The server currently exposes **108 tools**. `analysis/mcp-tool-scan.txt` contains the 78 exact tool names discovered during analysis of the original application; the smoke test verifies that none are missing.

Major groups:

- project: open/save/export/search/undo/redo/config/recent/archive/rename/assets
- timeline: clips, zooms, layouts, masks, captions, shortcuts, cursor ranges and audio tracks
- transcript: generate/get/replace/cut/fillers/pauses/SRT
- recording: lifecycle, pause/resume/restart/cancel, markers, windows/devices, recovery and preferences
- playback: playhead positioning and frame capture
- presets: create/apply/list/update/remove plus self-hosted synchronization
- export/share: file export, local links, self-hosted links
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
    client.tool("zoom_add", {
        "projectPath": "/tmp/demo.openstudio",
        "start": 0.5,
        "end": 2.0,
        "scale": 1.6
    })
    print(client.tool("project_export", {
        "projectPath": "/tmp/demo.openstudio",
        "outputPath": "/tmp/demo-export.mp4"
    }))
finally:
    client.close()
```

## Environment variables

- `OPENSTUDIO_SHARE_SERVER` — default self-hosted share server URL
- `OPENSTUDIO_SHARE_TOKEN` — default bearer token for that server
- `OPENSTUDIO_CAPTURE_DEBUG` — enables capture-stage diagnostics on stderr for debugging

Prefer the Export inspector + Keychain token storage for interactive app use.
