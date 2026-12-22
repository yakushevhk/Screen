#!/usr/bin/env python3
"""Create the deterministic open-footage project used by native UI probes."""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from mcp_client import MCPClient


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: create_ui_fixture.py MEDIA_PATH PROJECT_PATH")
    media = str(Path(sys.argv[1]).resolve())
    project = str(Path(sys.argv[2]).resolve())
    client = MCPClient()
    try:
        client.tool("project_create", {"projectPath": project, "mediaPath": media})
        info = json.loads(client.tool("project_info", {"projectPath": project}))
        duration = max(1.0, float(info.get("duration", 8)))
        split = duration * 0.52
        client.tool("timeline_split", {"projectPath": project, "time": split})
        client.tool("project_config_update", {"projectPath": project, "padding": 64, "cornerRadius": 42, "shadow": 0, "backgroundHex": "#000000", "backgroundStyle": "solid", "captionsEnabled": True, "clickEffects": True, "clickSoundsEnabled": True, "clickSoundStyle": "pop", "exportFrameRate": 30, "exportResolution": "720p", "exportCodec": "h264", "exportHardwareAcceleration": True, "recordingCountdownSeconds": 0, "hideAppWhileRecording": False})
        client.tool("zoom_add", {"projectPath": project, "start": duration * 0.12, "end": duration * 0.32, "scale": 1.62, "centerX": 0.58, "centerY": 0.42, "transitionIn": 0.28, "transitionOut": 0.34})
        client.tool("layout_add", {"projectPath": project, "start": duration * 0.18, "end": duration * 0.58, "mode": "overlay", "anchor": "bottomRight", "size": 0.22, "cornerRadius": 28})
        client.tool("mask_add", {"projectPath": project, "start": duration * 0.40, "end": duration * 0.72, "x": 0.74, "y": 0.18, "width": 0.18, "height": 0.18, "cornerRadius": 24})
        client.tool("caption_add", {"projectPath": project, "start": duration * 0.08, "end": duration * 0.36, "text": "Native dark editing workflow", "fontSize": 42, "positionY": 0.84})
        client.tool("cursor_add", {"projectPath": project, "start": 0, "end": duration, "scale": 1.15, "style": "arrow"})
        client.tool("title_card_add", {"projectPath": project, "start": duration * 0.56, "end": duration * 0.86, "title": "OpenStudio Native", "subtitle": "Amulet black editor", "template": "lowerThird", "x": 0.5, "y": 0.72})
        client.tool("annotation_add", {"projectPath": project, "start": duration * 0.34, "end": duration * 0.62, "kind": "arrow", "x": 0.30, "y": 0.56, "endX": 0.48, "endY": 0.40, "size": 1})
        client.tool("shortcut_add", {"projectPath": project, "start": duration * 0.20, "end": duration * 0.43, "keys": "⌘B"})
        final = json.loads(client.tool("project_info", {"projectPath": project}))
        print(json.dumps({"projectPath": project, "duration": final.get("duration"), "clips": final.get("clips")}, sort_keys=True))
    finally:
        client.close()


if __name__ == "__main__":
    main()
