#!/usr/bin/env python3
"""Reproducible smoke verification for the native reconstruction.

Runs build-level MCP checks that do not need camera/microphone hardware:
exact original MCP surface coverage, synthetic camera/audio sync measurement,
project package/export behavior, OCR search, undo/redo and playback frame capture.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import socket
import urllib.request
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mcp_client import MCPClient

ROOT = Path(__file__).resolve().parents[1]
SCAN = ROOT / "analysis" / "mcp-tool-scan.txt"
FFMPEG = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
FFPROBE = shutil.which("ffprobe") or "/opt/homebrew/bin/ffprobe"


def run(command, timeout=30):
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    if result.returncode != 0:
        raise RuntimeError(f"command failed: {' '.join(command)}\n{result.stderr}")
    return result.stdout.strip()


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def main():
    require(os.path.exists(FFMPEG), "ffmpeg is required for smoke media generation")
    require(SCAN.exists(), "original MCP scan is missing")
    work = Path(tempfile.mkdtemp(prefix="openstudio-smoke-"))
    print(f"workdir {work}")

    source = work / "two-video-audio.mp4"
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=3",
        "-f", "lavfi", "-i", "color=black:size=160x90:rate=30:duration=3,drawbox=x=0:y=0:w=iw:h=ih:color=white:t=fill:enable='between(t,1.7,2.0)'",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=3,volume='if(between(t,1.45,1.55),1,0)':eval=frame",
        "-map", "0:v", "-map", "1:v", "-map", "2:a",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", "-y", str(source)
    ], 30)

    share_root = work / "share-server-files"
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    share_port = sock.getsockname()[1]
    sock.close()
    share_token = "smoke-token"
    share_server = subprocess.Popen([
        sys.executable, str(ROOT / "Scripts" / "share_server.py"),
        "--host", "127.0.0.1", "--port", str(share_port), "--root", str(share_root), "--token", share_token
    ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    os.environ["OPENSTUDIO_SHARE_SERVER"] = f"http://127.0.0.1:{share_port}"
    os.environ["OPENSTUDIO_SHARE_TOKEN"] = share_token
    time.sleep(0.3)

    client = MCPClient()
    try:
        tools = client.rpc("tools/list", {})["result"]["tools"]
        original = SCAN.read_text().splitlines()[1:]
        missing = [name for name in original if name not in {tool["name"] for tool in tools}]
        require(not missing, f"exact original MCP tools missing: {missing}")
        print(f"mcp-surface ok ({len(tools)} tools, 0 missing of {len(original)})")

        sync = json.loads(client.tool("camera_measure_delay", {"mediaPath": str(source)}, 20))
        require(sync["method"] in {"audiovisual-transient", "track-start-offset"}, "unexpected sync method")
        print(f"camera-sync ok ({sync['method']}, offset {sync['trackOffsetSeconds']:.3f}s)")

        project = work / "smoke.openstudio"
        client.tool("project_create_from_video", {"mediaPath": str(source), "projectPath": str(project)}, 30)
        require((project / "project.json").exists(), "project package was not created")
        require((project / "thumbnail.png").exists(), "project thumbnail was not created")
        require((project / "metadata.json").exists(), "project metadata was not created")
        print("project-package ok")

        contents = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        require(contents["clips"], "project has no clips")
        client.tool("zoom_add", {"projectPath": str(project), "start": 0.2, "end": 1.2, "scale": 1.5})
        client.tool("layout_add", {"projectPath": str(project), "start": 0, "end": 2, "mode": "overlay"})
        client.tool("mask_add", {"projectPath": str(project), "start": 0, "end": 1, "x": 0.1, "y": 0.1, "width": 0.2, "height": 0.2, "kind": "blur"})
        client.tool("caption_add", {"projectPath": str(project), "start": 0, "end": 1.5, "text": "Smoke caption"})
        client.tool("project_undo", {"projectPath": str(project)})
        client.tool("project_redo", {"projectPath": str(project)})
        print("timeline-mutations ok")

        matches = json.loads(client.tool("project_search_text", {"projectPath": str(project), "query": "00:00"}))
        require(matches, "OCR search found no timestamp text")
        print(f"ocr-search ok ({len(matches)} matches)")

        frame_path = work / "frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(frame_path)}, 20)
        require(frame_path.exists() and frame_path.stat().st_size > 1000, "playback frame was not captured")
        print("playback-frame ok")

        output = work / "export.mp4"
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(output)}, 60)
        duration = float(run([FFPROBE, "-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", str(output)]))
        require(duration > 1.0, f"export duration too short: {duration}")
        print(f"export ok ({duration:.2f}s)")

        archive = work / "smoke.zip"
        client.tool("project_copy_and_zip", {"projectPath": str(project), "outputPath": str(archive)}, 30)
        require(archive.exists() and archive.stat().st_size > 1000, "project archive was not created")
        print("project-archive ok")

        share = json.loads(client.tool("share_create_link", {"mediaPath": str(output)}, 30))
        require(share.get("backend") == "self-hosted", "self-hosted share backend was not selected")
        prefix = urllib.request.urlopen(share["url"], timeout=5).read(16)
        require(prefix.startswith(b"\x00\x00\x00"), "shared file did not download")
        pushed = json.loads(client.tool("preset_sync", {"direction": "push"}, 20))
        pulled = json.loads(client.tool("preset_sync", {"direction": "pull"}, 20))
        require(pushed.get("direction") == "push" and pulled.get("direction") == "pull", "preset sync failed")
        print("self-hosted-share/preset-sync ok")
    finally:
        client.close()
        share_server.terminate()
        try:
            share_server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            share_server.kill()

    print("SMOKE TEST PASSED")


if __name__ == "__main__":
    main()
