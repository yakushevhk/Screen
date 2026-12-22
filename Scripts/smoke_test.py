#!/usr/bin/env python3
"""Reproducible smoke verification for the native reconstruction.

Runs build-level MCP checks that do not need camera/microphone hardware:
exact original MCP surface coverage, synthetic camera/audio sync measurement,
project package/export behavior, OCR search, undo/redo and playback frame capture.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import socket
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import threading
import struct
import zlib
import math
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


def write_png(path, width, height, pixel):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    rows = []
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            row.extend(pixel(x, y))
        rows.append(bytes(row))
    payload = zlib.compress(b"".join(rows))
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) + chunk(b"IDAT", payload) + chunk(b"IEND", b"")
    path.write_bytes(png)


def arrow_cursor_png(path):
    polygon = [(6, 4), (6, 38), (16, 28), (23, 44), (29, 41), (22, 26), (34, 26)]
    def inside(x, y):
        hit = False
        j = len(polygon) - 1
        for i, (xi, yi) in enumerate(polygon):
            xj, yj = polygon[j]
            if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / ((yj - yi) or 1) + xi:
                hit = not hit
            j = i
        return hit
    write_png(path, 32, 46, lambda x, y: (255, 24, 64, 255) if inside(x, y) else (0, 0, 0, 0))


def main():
    require(os.path.exists(FFMPEG), "ffmpeg is required for smoke media generation")
    require(SCAN.exists(), "original MCP scan is missing")
    work = Path(tempfile.mkdtemp(prefix="openstudio-smoke-"))
    print(f"workdir {work}")

    converter_test = work / "capture-drawing-test"
    run([
        "swiftc", "-O", "-o", str(converter_test),
        str(ROOT / "Sources" / "Models.swift"),
        str(ROOT / "Sources" / "CaptureDrawingConverter.swift"),
        str(ROOT / "Scripts" / "capture_drawing_test" / "main.swift"),
        "-framework", "CoreMedia", "-framework", "CoreGraphics",
    ], 60)
    run([str(converter_test)], 10)
    print("capture-drawing-converter ok")

    click_sound_test = work / "click-sound-test"
    run([
        "swiftc", "-O", "-o", str(click_sound_test),
        str(ROOT / "Sources" / "Models.swift"),
        str(ROOT / "Sources" / "ClickSoundSynth.swift"),
        str(ROOT / "Scripts" / "click_sound_test" / "main.swift"),
        "-framework", "AVFoundation", "-framework", "CoreMedia", "-framework", "CoreGraphics",
    ], 60)
    run([str(click_sound_test), str(work / "click-sounds")], 10)
    print("click-sound-styles ok (8 synthesized styles non-silent/distinct)")

    narration_fixture = work / "narration-activity.wav"
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
        "-af", "volume='if(between(t,1.2,2.2),0.05,0)':eval=frame",
        "-ac", "1", "-ar", "44100", "-y", str(narration_fixture)
    ], 20)
    narration_test = work / "narration-activity-test"
    run([
        "swiftc", "-parse-as-library", "-O", "-o", str(narration_test),
        str(ROOT / "Sources" / "Models.swift"),
        str(ROOT / "Sources" / "NarrationActivityAnalyzer.swift"),
        str(ROOT / "Scripts" / "narration_activity_test" / "narration_activity_test.swift"),
        "-framework", "AVFoundation", "-framework", "CoreMedia", "-framework", "CoreGraphics",
    ], 60)
    narration_result = run([str(narration_test), str(narration_fixture)], 15)
    require("narration-intervals" in narration_result, f"narration activity harness malformed: {narration_result}")
    print("narration-activity-detection ok (active burst found, silence rejected)")

    source = work / "two-video-audio.mp4"
    cursor_png = work / "custom-cursor.png"
    arrow_cursor_png(cursor_png)
    click_sample = work / "click-sample.wav"
    music_sample = work / "music-sample.wav"
    voiceover_sample = work / "voiceover-sample.wav"
    hover_source = work / "hover-control.mp4"
    pause_source = work / "pause-media.mp4"
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "color=black:size=320x180:rate=10:duration=3,drawbox=x=40:y=42:w=72:h=34:color=white:t=fill:enable='between(t,1.0,1.6)'",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", str(hover_source)
    ], 20)
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=3",
        "-f", "lavfi", "-i", "color=black:size=160x90:rate=30:duration=3,drawbox=x=0:y=0:w=iw:h=ih:color=white:t=fill:enable='between(t,1.7,2.0)'",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=3,volume='if(between(t,1.45,1.55),1,0)':eval=frame",
        "-map", "0:v", "-map", "1:v", "-map", "2:a",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", "-y", str(source)
    ], 30)
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=10:duration=4",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=4,volume='if(between(t,1.8,2.2),1,0)':eval=frame",
        "-map", "0:v", "-map", "1:a",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", "-y", str(pause_source)
    ], 30)
    overlap_red = work / "overlap-red.mp4"
    overlap_blue = work / "overlap-blue.mp4"
    for target, color, frequency in [(overlap_red, "red", 440), (overlap_blue, "blue", 880)]:
        run([
            FFMPEG, "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"color={color}:size=640x360:rate=30:duration=3",
            "-f", "lavfi", "-i", f"sine=frequency={frequency}:duration=3,volume=0.35",
            "-map", "0:v", "-map", "1:a",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", "-y", str(target)
        ], 25)
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "sine=frequency=2400:duration=0.08",
        "-af", "volume=0.8", "-ac", "1", "-ar", "48000", "-y", str(click_sample)
    ], 20)
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "sine=frequency=220:duration=3,volume=0.9",
        "-ac", "1", "-ar", "48000", "-y", str(music_sample)
    ], 20)
    run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=1,volume=0.01",
        "-ac", "1", "-ar", "48000", "-y", str(voiceover_sample)
    ], 20)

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
    os.environ["OPENSTUDIO_SHARE_DESTINATIONS"] = str(work / "share-destinations.json")
    plugin_directory = work / "share-plugins"
    plugin_directory.mkdir()
    shutil.copy2(ROOT / "Scripts" / "share_plugins" / "local_copy.py", plugin_directory / "local_copy.py")
    os.environ["OPENSTUDIO_SHARE_PLUGINS"] = str(plugin_directory)
    os.environ["OPENSTUDIO_PLUGIN_OUTPUT"] = str(work / "plugin-output")
    time.sleep(0.3)

    webhook_received = work / "webhook-received.bin"
    webhook_header_ok = {"value": False}
    class WebhookHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass
        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(length)
            content_type = self.headers.get("Content-Type", "")
            webhook_header_ok["value"] = self.headers.get("X-OpenStudio-Test") == "smoke"
            if "multipart/form-data" not in content_type or b"filename=\"two-video-audio.mp4\"" not in body:
                payload = json.dumps({"error": "bad multipart upload"}).encode()
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
            marker = b"filename=\"two-video-audio.mp4\""
            marker_position = body.find(marker)
            first = body.find(b"\r\n\r\n", marker_position) if marker_position >= 0 else -1
            end = body.rfind(b"\r\n--")
            if first >= 0 and end > first:
                webhook_received.write_bytes(body[first + 4:end])
            payload = json.dumps({"result": {"url": "https://uploads.example.test/two-video-audio.mp4"}}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
    webhook_sock = socket.socket()
    webhook_sock.bind(("127.0.0.1", 0))
    webhook_port = webhook_sock.getsockname()[1]
    webhook_sock.close()
    webhook_server = ThreadingHTTPServer(("127.0.0.1", webhook_port), WebhookHandler)
    threading.Thread(target=webhook_server.serve_forever, daemon=True).start()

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

        accessibility_probe = json.loads(client.tool("accessibility_probe", {"x": 0.5, "y": 0.5, "prompt": False}, 10))
        require("trusted" in accessibility_probe and isinstance(accessibility_probe["trusted"], bool), f"accessibility probe malformed: {accessibility_probe}")
        print(f"accessibility-probe ok (trusted={accessibility_probe['trusted']}, graceful metadata fallback)")

        hovers = json.loads(client.tool("cursor_detect_hover_changes", {"mediaPath": str(hover_source), "duration": 2.2, "sampleInterval": 0.12}, 30))
        control_hovers = [hover for hover in hovers if hover.get("controlLike")]
        require(control_hovers, f"control-shaped hover was not detected: {hovers}")
        hover = control_hovers[0]
        require(abs(hover["x"] - 0.2375) < 0.13 and abs(hover["y"] - 0.3278) < 0.13, f"hover center inaccurate: {hover}")
        require(hover.get("fillRatio", 0) > 0.25 and hover.get("score", 0) > 0, f"hover confidence metadata missing: {hover}")
        print("semantic-hover ok (control-shaped component, center/confidence metadata)")

        project = work / "smoke.openstudio"
        sidecar = source.with_suffix(".interactions.json")
        sidecar.write_text(json.dumps([{"time": 0.4, "type": "marker", "x": 0.5, "y": 0.5}]))
        client.tool("project_create_from_video", {"mediaPath": str(source), "projectPath": str(project)}, 30)
        require((project / "project.json").exists(), "project package was not created")
        require((project / "thumbnail.png").exists(), "project thumbnail was not created")
        require((project / "metadata.json").exists(), "project metadata was not created")
        print("project-package ok")

        # Recovered/hand-authored projects may contain a trim tail beyond the
        # real media duration. Composition must clamp that range instead of
        # rejecting the whole project.
        corrupt_project = work / "out-of-range-trim.openstudio"
        shutil.copytree(project, corrupt_project)
        corrupt_json = corrupt_project / "project.json"
        corrupt_document = json.loads(corrupt_json.read_text())
        corrupt_document["clips"][0]["sourceEnd"] = float(corrupt_document["clips"][0]["sourceEnd"]) + 30
        corrupt_json.write_text(json.dumps(corrupt_document))
        corrupt_frame = work / "out-of-range-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(corrupt_project), "time": 0.6, "outputPath": str(corrupt_frame)}, 20)
        require(corrupt_frame.exists() and corrupt_frame.stat().st_size > 1000, "out-of-range trim project did not compose")
        print("out-of-range-trim clamping ok")

        contents = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        require(contents["clips"], "project has no clips")
        require(len(contents.get("interactionEvents", [])) == 1, "recording interaction sidecar was not imported")
        default_settings = contents.get("settings", {})
        require(default_settings.get("backgroundHex", "").upper() == "#000000", "Amulet default background is not black")
        require(default_settings.get("backgroundGradientHex", "").upper() == "#000000", "Amulet default gradient is not black")
        require(abs(default_settings.get("cornerRadius", -1) - 42) < 0.001, "Amulet default canvas radius changed")
        require(abs(default_settings.get("shadow", -1)) < 0.001, "Amulet default canvas is not flat")
        require(default_settings.get("clickEffectColorHex", "").upper() == "#FFFFFF", "Amulet default click accent is not white")
        require(default_settings.get("cursorEmphasisColorHex", "").upper() == "#FFFFFF", "Amulet default cursor emphasis is not white")
        print("amulet-defaults ok (black flat canvas, rounded radius, white accents)")

        # Synthetic telemetry makes the automatic shot planner deterministic in CI:
        # two nearby clicks, a typing burst, and continuous pointer movement.
        project_json = project / "project.json"
        document = json.loads(project_json.read_text())
        events = []
        for index in range(31):
            t = index / 10
            events.append({"time": t, "type": "mouseMove", "x": 0.25 + 0.5 * t / 3, "y": 0.35 + 0.12 * (index % 5) / 4})
        events += [
            {"time": 1.0, "type": "click", "x": 0.36, "y": 0.4},
            {"time": 1.55, "type": "click", "x": 0.42, "y": 0.42},
            {"time": 1.7, "type": "keyDown", "x": 0.42, "y": 0.42, "keys": "A"},
            {"time": 1.88, "type": "keyDown", "x": 0.42, "y": 0.42, "keys": "B"},
            {"time": 2.05, "type": "keyDown", "x": 0.42, "y": 0.42, "keys": "C"},
            {"time": 1.2, "type": "marker", "x": 0.42, "y": 0.42},
        ]
        document["interactionEvents"] = sorted(events, key=lambda event: event["time"])
        freehand_points = [
            {"x": 0.3 + 0.16 * math.cos(index / 31 * 2 * math.pi), "y": 0.5 + 0.1 * math.sin(index / 31 * 2 * math.pi)}
            for index in range(32)
        ]
        document["annotations"] = document.get("annotations", []) + [{
            "id": "22222222-2222-2222-2222-222222222222", "start": 0, "end": 2.6, "kind": "freehand",
            "x": 0.5, "y": 0.5, "endX": 0.62, "endY": 0.38, "width": 0.28, "height": 0.2,
            "text": "", "points": freehand_points, "style": "accent", "size": 1.1, "dim": 0.65,
        }]
        project_json.write_text(json.dumps(document, indent=2, sort_keys=True))
        generated = client.tool("zoom_generate_automatic", {"projectPath": str(project)}, 10)
        require("Generated" in generated, "automatic zoom planner did not run")
        contents = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        require(any(zoom.get("origin") == "automatic" and zoom.get("followCursor") for zoom in contents.get("zooms", [])), "automatic follow-cursor zoom missing")
        print("automatic-zoom-planner ok")

        client.tool("annotation_add", {"projectPath": str(project), "kind": "text", "start": 0.3, "end": 2.4, "x": 0.5, "y": 0.18, "text": "Smoke annotation"}, 10)
        client.tool("annotation_add", {"projectPath": str(project), "kind": "arrow", "start": 0.4, "end": 2.2, "x": 0.3, "y": 0.3, "endX": 0.42, "endY": 0.43}, 10)
        client.tool("annotation_add", {"projectPath": str(project), "kind": "spotlight", "start": 1.4, "end": 2.8, "x": 0.58, "y": 0.52, "width": 0.3, "height": 0.28}, 10)
        client.tool("annotation_add", {"projectPath": str(project), "kind": "rectangle", "start": 0.4, "end": 2.1, "x": 0.25, "y": 0.2, "width": 0.2, "height": 0.16, "style": "blue"}, 10)
        client.tool("annotation_add", {"projectPath": str(project), "kind": "ellipse", "start": 0.4, "end": 2.1, "x": 0.75, "y": 0.64, "width": 0.18, "height": 0.16, "style": "light"}, 10)
        client.tool("annotation_add", {"projectPath": str(project), "kind": "line", "start": 0.4, "end": 2.1, "x": 0.2, "y": 0.75, "endX": 0.48, "endY": 0.62, "style": "accent"}, 10)
        client.tool("cursor_add", {"projectPath": str(project), "start": 0, "end": 1, "style": "magnifier", "scale": 1.2}, 10)
        contents = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        require(len(contents.get("annotations", [])) == 7, "annotations were not saved")
        require(any(item.get("kind") == "rectangle" for item in contents.get("annotations", [])), "shape annotations were not saved")
        require(any(item.get("kind") == "freehand" and len(item.get("points", [])) == 32 for item in contents.get("annotations", [])), "freehand annotation points were not saved")
        require(any(item.get("style") == "magnifier" for item in contents.get("cursorSegments", [])), "expanded cursor style was not saved")
        print("annotations/cursor-style-library ok")

        client.tool("zoom_add", {"projectPath": str(project), "start": 0.2, "end": 1.2, "scale": 1.5})
        client.tool("zoom_add", {"projectPath": str(project), "start": 0, "end": 1.5, "scale": 1.35})
        client.tool("layout_add", {"projectPath": str(project), "start": 0, "end": 2, "mode": "overlay"})
        client.tool("mask_add", {"projectPath": str(project), "start": 0, "end": 1, "x": 0.1, "y": 0.1, "width": 0.2, "height": 0.2, "kind": "blur"})
        client.tool("caption_add", {"projectPath": str(project), "start": 0, "end": 1.5, "text": "Smoke caption"})
        client.tool("project_undo", {"projectPath": str(project)})
        client.tool("project_redo", {"projectPath": str(project)})
        client.tool("timeline_split", {"projectPath": str(project), "time": 1.5}, 10)
        before_reorder_document = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        before_reorder = before_reorder_document["clips"]
        tracked_zoom = next((zoom for zoom in before_reorder_document.get("zooms", []) if abs(zoom.get("start", 99) - 0.2) < 0.03 and abs(zoom.get("scale", 0) - 1.5) < 0.01), None)
        boundary_zoom = next((zoom for zoom in before_reorder_document.get("zooms", []) if abs(zoom.get("start", 99)) < 0.03 and abs(zoom.get("end", 99) - 1.5) < 0.03 and abs(zoom.get("scale", 0) - 1.35) < 0.01), None)
        require(tracked_zoom and boundary_zoom, "manual zoom fixtures missing before reorder validation")
        client.tool("clip_move", {"projectPath": str(project), "index": 0, "toIndex": 1}, 10)
        reordered_document = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        reordered = reordered_document["clips"]
        require(len(reordered) == 2 and reordered[0]["id"] == before_reorder[1]["id"] and reordered[1]["id"] == before_reorder[0]["id"], "clip_move did not reorder the timeline")
        moved_zoom = next((zoom for zoom in reordered_document.get("zooms", []) if zoom.get("id") == tracked_zoom.get("id")), None)
        require(moved_zoom and abs(moved_zoom.get("start", 0) - 1.7) < 0.04 and abs(moved_zoom.get("end", 0) - 2.7) < 0.04, f"zoom did not remain attached to its source scene after reorder: {moved_zoom}")
        moved_boundary_zoom = next((zoom for zoom in reordered_document.get("zooms", []) if zoom.get("id") == boundary_zoom.get("id")), None)
        require(moved_boundary_zoom and abs(moved_boundary_zoom.get("start", 0) - 1.5) < 0.04 and abs(moved_boundary_zoom.get("end", 0) - 3.0) < 0.04, f"boundary-aligned zoom collapsed or detached after reorder: {moved_boundary_zoom}")
        client.tool("clip_move", {"projectPath": str(project), "index": 0, "toIndex": 1}, 10)
        restored_document = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        restored_order = restored_document["clips"]
        require([clip["id"] for clip in restored_order] == [clip["id"] for clip in before_reorder], "clip_move did not restore the original timeline order")
        restored_zoom = next((zoom for zoom in restored_document.get("zooms", []) if zoom.get("id") == tracked_zoom.get("id")), None)
        require(restored_zoom and abs(restored_zoom.get("start", 99) - 0.2) < 0.04 and abs(restored_zoom.get("end", 99) - 1.2) < 0.04, f"zoom did not remap back after reverse reorder: {restored_zoom}")
        restored_boundary_zoom = next((zoom for zoom in restored_document.get("zooms", []) if zoom.get("id") == boundary_zoom.get("id")), None)
        require(restored_boundary_zoom and abs(restored_boundary_zoom.get("start", 99)) < 0.04 and abs(restored_boundary_zoom.get("end", 99) - 1.5) < 0.04, f"boundary-aligned zoom did not remap back after reverse reorder: {restored_boundary_zoom}")
        print("timeline-mutations ok (split, reorder, interior/boundary overlay attachment, undo/redo)")

        duplicate_project = work / "duplicate-ripple.openstudio"
        client.tool("project_create_from_video", {"mediaPath": str(source), "projectPath": str(duplicate_project)}, 30)
        client.tool("zoom_add", {"projectPath": str(duplicate_project), "start": 1.8, "end": 2.1, "scale": 1.5}, 10)
        client.tool("clip_update", {"projectPath": str(duplicate_project), "index": 0, "transitionAfter": "flash", "transitionDurationAfter": 0.4}, 10)
        client.tool("timeline_split", {"projectPath": str(duplicate_project), "time": 1.5}, 10)
        split_document = json.loads(client.tool("project_get_contents", {"projectPath": str(duplicate_project)}))
        require(len(split_document["clips"]) == 2, "duplicate fixture split did not produce two clips")
        require(not split_document["clips"][0].get("transitionAfter") and split_document["clips"][0].get("overlapAfter", 0) == 0, "split incorrectly kept the outgoing transition on the internal cut")
        require(split_document["clips"][1].get("transitionAfter") == "flash", "split did not preserve the outgoing transition on the remainder")
        duplicate_result = json.loads(client.tool("clip_duplicate", {"projectPath": str(duplicate_project), "index": 0}, 10))
        duplicated_document = json.loads(client.tool("project_get_contents", {"projectPath": str(duplicate_project)}))
        require(len(duplicated_document["clips"]) == 3 and duplicated_document["clips"][1]["id"] == duplicate_result["clipID"], "clip_duplicate did not insert the returned clip after the source")
        duplicated_zoom = duplicated_document["zooms"][0]
        require(abs(duplicated_zoom["start"] - 3.3) < 0.04 and abs(duplicated_zoom["end"] - 3.6) < 0.04, f"duplicate did not ripple later overlays: {duplicated_zoom}")
        client.tool("clip_remove", {"projectPath": str(duplicate_project), "index": 1}, 10)
        restored_duplicate_document = json.loads(client.tool("project_get_contents", {"projectPath": str(duplicate_project)}))
        restored_duplicate_zoom = restored_duplicate_document["zooms"][0]
        require(len(restored_duplicate_document["clips"]) == 2 and abs(restored_duplicate_zoom["start"] - 1.8) < 0.04 and abs(restored_duplicate_zoom["end"] - 2.1) < 0.04, f"ripple delete did not restore overlay timing: {restored_duplicate_zoom}")

        client.tool("zoom_add", {"projectPath": str(duplicate_project), "start": 1.0, "end": 1.8, "scale": 1.6}, 10)
        client.tool("clip_update", {"projectPath": str(duplicate_project), "index": 0, "sourceEnd": 1.2}, 10)
        trimmed_document = json.loads(client.tool("project_get_contents", {"projectPath": str(duplicate_project)}))
        crossing_zoom = next((zoom for zoom in trimmed_document.get("zooms", []) if abs(zoom.get("scale", 0) - 1.6) < 0.01), None)
        require(crossing_zoom and abs(crossing_zoom.get("start", 0) - 1.0) < 0.04 and abs(crossing_zoom.get("end", 0) - 1.5) < 0.04, f"crossing zoom did not ripple with source-end trim: {crossing_zoom}")
        client.tool("clip_update", {"projectPath": str(duplicate_project), "index": 0, "sourceEnd": 1.5}, 10)
        untrimmed_document = json.loads(client.tool("project_get_contents", {"projectPath": str(duplicate_project)}))
        crossing_zoom = next((zoom for zoom in untrimmed_document.get("zooms", []) if abs(zoom.get("scale", 0) - 1.6) < 0.01), None)
        require(crossing_zoom and abs(crossing_zoom.get("end", 0) - 1.8) < 0.04, f"crossing zoom did not restore after trim revert: {crossing_zoom}")
        print("clip-duplicate/ripple-delete ok (MCP duplication, transition ownership, overlay restoration, trim ripple)")

        detected_silence = json.loads(client.tool("audio_detect_silence", {"mediaPath": str(pause_source), "thresholdDB": -38, "minimumDuration": 0.5}, 20))
        require(len(detected_silence) == 2, f"expected two silence ranges, got {detected_silence}")
        pause_project = work / "pause-tightening.openstudio"
        client.tool("project_create_from_video", {"mediaPath": str(pause_source), "projectPath": str(pause_project)}, 30)
        client.tool("project_config_update", {
            "projectPath": str(pause_project),
            "pauseTighteningThresholdDB": -38,
            "pauseTighteningMinimumDuration": 0.5,
            "pauseTighteningPadding": 0.12,
        }, 10)
        client.tool("transcript_replace", {
            "projectPath": str(pause_project),
            "words": [
                {"word": "hello", "start": 1.85, "end": 2.05, "confidence": 1},
                {"word": "world", "start": 2.05, "end": 2.15, "confidence": 1},
            ],
        }, 10)
        before_pause_captions = json.loads(client.tool("project_get_contents", {"projectPath": str(pause_project)})).get("captions", [])
        require(before_pause_captions and before_pause_captions[0]["start"] > 1.7, f"source caption was not initialized before tightening: {before_pause_captions}")
        tighten_result = client.tool("transcript_tighten_pauses", {"projectPath": str(pause_project)}, 20)
        require("Tightened 2 silent pauses" in tighten_result, f"unexpected pause tightening result: {tighten_result}")
        pause_contents = json.loads(client.tool("project_get_contents", {"projectPath": str(pause_project)}))
        pause_clips = pause_contents.get("clips", [])
        playback_duration = sum((clip["sourceEnd"] - clip["sourceStart"]) / max(clip.get("speed", 1), 0.01) for clip in pause_clips)
        require(len(pause_clips) == 3 and playback_duration < 1.1, f"silence removal produced wrong timeline: {pause_clips}")
        pause_captions = pause_contents.get("captions", [])
        require(len(pause_captions) == 1 and 0.2 < pause_captions[0]["start"] < 0.4 and 0.65 < pause_captions[0]["end"] < 0.85, f"captions did not remap through silence cuts: {pause_captions}")
        print("smart-pause-tightening ok (2 silences removed into conservative padded cuts, captions remapped)")

        matches = json.loads(client.tool("project_search_text", {"projectPath": str(project), "query": "00:00"}))
        require(matches, "OCR search found no timestamp text")
        print(f"ocr-search ok ({len(matches)} matches)")

        sensitive = json.loads(client.tool("scan_sensitive", {"mediaPath": str(source), "duration": 3, "customPhrases": "00:00", "includeFaces": False}, 20))
        require(any(item.get("kind") == "customPhrase" for item in sensitive), f"sensitive scan missed the custom phrase: {sensitive}")
        print("sensitive-scan ok (OCR/custom phrase detection)")

        frame_path = work / "frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(frame_path)}, 20)
        require(frame_path.exists() and frame_path.stat().st_size > 1000, "playback frame was not captured")
        print("playback-frame ok")

        client.tool("title_card_add", {
            "projectPath": str(project), "template": "lowerThird", "start": 0.2, "end": 1.1,
            "title": "Smoke title", "subtitle": "Branded lower third", "accentHex": "#FFD166",
        }, 10)
        contents = json.loads(client.tool("project_get_contents", {"projectPath": str(project)}))
        require(any(card.get("template") == "lowerThird" and card.get("title") == "Smoke title" for card in contents.get("titleCards", [])), "title card was not saved")
        title_frame = work / "title-card-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.65, "outputPath": str(title_frame)}, 20)
        require(title_frame.exists() and title_frame.read_bytes() != frame_path.read_bytes(), "title card had no visual effect")
        client.tool("title_card_update", {"projectPath": str(project), "index": 0, "subtitle": "Updated subtitle"}, 10)
        client.tool("title_card_update", {"projectPath": str(project), "index": 0, "subtitle": "Branded lower third"}, 10)
        print("title-cards ok (lower-third persisted and rendered)")

        # The Amulet default canvas is intentionally pure black. Dimming black
        # by another 50% is still mathematically black, so the corner probe
        # needs a temporary visible canvas color to measure the effect.
        client.tool("project_config_update", {
            "projectPath": str(project),
            "backgroundHex": "#384256", "backgroundGradientHex": "#384256", "backgroundStyle": "solid",
        }, 10)
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(frame_path)}, 20)
        client.tool("project_config_update", {
            "projectPath": str(project), "cursorEmphasis": "spotlight",
            "cursorEmphasisRadius": 0.12, "cursorEmphasisDim": 0.5,
        }, 10)
        cursor_spotlight_frame = work / "cursor-spotlight-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(cursor_spotlight_frame)}, 20)
        require(cursor_spotlight_frame.exists() and cursor_spotlight_frame.read_bytes() != frame_path.read_bytes(), "cursor spotlight had no visual effect")
        def corner_luma(path):
            probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=width,height", "-of", "json", str(path)]))
            stream = probe["streams"][0]
            width, height = int(stream["width"]), int(stream["height"])
            raw = subprocess.run([FFMPEG, "-hide_banner", "-loglevel", "error", "-i", str(path), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-"], capture_output=True, check=True).stdout
            total = count = 0
            size = min(48, width // 4, height // 4)
            for yy in range(size):
                for xx in range(size):
                    offset = (yy * width + xx) * 4
                    total += int(raw[offset]) * 0.2126 + int(raw[offset + 1]) * 0.7152 + int(raw[offset + 2]) * 0.0722
                    count += 1
            return total / max(1, count)
        normal_luma = corner_luma(frame_path)
        spotlight_luma = corner_luma(cursor_spotlight_frame)
        require(spotlight_luma < normal_luma * 0.82, f"cursor spotlight did not dim outside corners enough ({spotlight_luma:.1f} vs {normal_luma:.1f})")
        client.tool("project_config_update", {"projectPath": str(project), "cursorEmphasis": "none"}, 10)
        print("cursor-spotlight ok (corner dimming verified)")

        click_effect_frames = []
        for click_style in ["ripple", "pulse", "press", "ring", "burst", "glow", "square", "double", "spark"]:
            client.tool("project_config_update", {"projectPath": str(project), "clickEffectStyle": click_style}, 10)
            click_frame = work / f"click-effect-{click_style}.png"
            client.tool("playback_capture_frame", {"projectPath": str(project), "time": 1.1, "outputPath": str(click_frame)}, 20)
            require(click_frame.exists() and click_frame.stat().st_size > 1000, f"click effect {click_style} did not render")
            click_effect_frames.append(click_frame.read_bytes())
        require(len(set(click_effect_frames)) == len(click_effect_frames), "visual click effects are not distinct")
        client.tool("project_config_update", {"projectPath": str(project), "clickEffectStyle": "ripple"}, 10)
        print("visual-click-effects ok (9 styles rendered distinctly)")

        transition_cut_frame = work / "transition-cut-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 1.5, "outputPath": str(transition_cut_frame)}, 20)
        client.tool("project_config_update", {"projectPath": str(project), "clipTransitionStyle": "fade", "clipTransitionDuration": 0.5}, 10)
        transition_fade_frame = work / "transition-fade-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 1.5, "outputPath": str(transition_fade_frame)}, 20)
        require(transition_fade_frame.exists() and transition_fade_frame.read_bytes() != transition_cut_frame.read_bytes(), "clip transition had no visual effect")
        cut_luma = corner_luma(transition_cut_frame)
        fade_luma = corner_luma(transition_fade_frame)
        require(fade_luma < cut_luma * 0.82, f"dip-to-black transition did not dim enough ({fade_luma:.1f} vs {cut_luma:.1f})")
        client.tool("project_config_update", {"projectPath": str(project), "clipTransitionStyle": "cut"}, 10)
        print("clip-transition ok (dip-to-black boundary dimming verified)")

        overlap_project = work / "overlap-transition.openstudio"
        client.tool("project_create_from_video", {"mediaPath": str(overlap_red), "projectPath": str(overlap_project)}, 30)
        client.tool("timeline_split", {"projectPath": str(overlap_project), "time": 1.5}, 10)
        client.tool("project_set_asset", {"projectPath": str(overlap_project), "mediaPath": str(overlap_blue), "index": 1, "resetRange": True}, 10)
        client.tool("clip_update", {"projectPath": str(overlap_project), "index": 1, "sourceEnd": 1.5}, 10)
        client.tool("zoom_add", {"projectPath": str(overlap_project), "start": 1.7, "end": 2.2, "scale": 1.4}, 10)
        client.tool("project_config_update", {"projectPath": str(overlap_project), "clipTransitionStyle": "crossfade", "clipTransitionDuration": 0.6}, 10)
        overlap_contents = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        overlap_values = [clip.get("overlapAfter", 0) for clip in overlap_contents.get("clips", [])]
        require(len(overlap_values) == 2 and abs(overlap_values[0] - 0.6) < 0.001 and overlap_values[1] == 0, f"crossfade overlap was not materialized: {overlap_values}")
        overlap_zoom = overlap_contents.get("zooms", [])[-1]
        require(abs(overlap_zoom["start"] - 1.1) < 0.03 and abs(overlap_zoom["end"] - 1.6) < 0.03, f"zoom timing did not ripple with overlap: {overlap_zoom}")
        overlap_info = json.loads(client.tool("project_info", {"projectPath": str(overlap_project)}))
        require(abs(overlap_info["duration"] - 2.4) < 0.03, f"overlap-aware duration incorrect: {overlap_info}")

        def center_rgb(path):
            probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=width,height", "-of", "json", str(path)]))
            stream = probe["streams"][0]
            width, height = int(stream["width"]), int(stream["height"])
            raw = subprocess.run([FFMPEG, "-hide_banner", "-loglevel", "error", "-i", str(path), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-"], capture_output=True, check=True).stdout
            offset = ((height // 2) * width + width // 2) * 4
            return tuple(raw[offset:offset + 3])

        overlap_frames = {}
        for label, time_value in [("before", 0.55), ("middle", 1.2), ("after", 1.9)]:
            frame = work / f"overlap-{label}.png"
            client.tool("playback_capture_frame", {"projectPath": str(overlap_project), "time": time_value, "outputPath": str(frame)}, 20)
            overlap_frames[label] = center_rgb(frame)
        before_rgb, middle_rgb, after_rgb = overlap_frames["before"], overlap_frames["middle"], overlap_frames["after"]
        require(before_rgb[0] > 150 and before_rgb[2] < 100, f"pre-overlap frame is not red-dominant: {before_rgb}")
        require(after_rgb[2] > 150 and after_rgb[0] < 100, f"post-overlap frame is not blue-dominant: {after_rgb}")
        require(middle_rgb[0] > 70 and middle_rgb[2] > 70, f"mid-overlap frame is not a true red/blue blend: {middle_rgb}")
        overlap_output = work / "overlap-transition.mp4"
        client.tool("project_export", {"projectPath": str(overlap_project), "outputPath": str(overlap_output)}, 60)
        overlap_probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "format=duration:stream=codec_type", "-of", "json", str(overlap_output)]))
        require(abs(float(overlap_probe["format"]["duration"]) - 2.4) < 0.12, f"overlapping export duration incorrect: {overlap_probe['format']['duration']}")
        require(any(stream.get("codec_type") == "audio" for stream in overlap_probe["streams"]), "overlapping export lost clip audio")

        def overlap_mean_volume(start):
            result = subprocess.run([FFMPEG, "-hide_banner", "-ss", str(start), "-t", "0.2", "-i", str(overlap_output), "-af", "volumedetect", "-f", "null", "-"], capture_output=True, text=True, check=True)
            matched = re.search(r"mean_volume:\s*(-?\d+(?:\.\d+)?) dB", result.stderr)
            require(matched, "ffmpeg did not report overlap export loudness")
            return float(matched.group(1))

        overlap_levels = [overlap_mean_volume(0.4), overlap_mean_volume(1.1), overlap_mean_volume(1.9)]
        require(abs(overlap_levels[1] - overlap_levels[0]) < 1.0 and abs(overlap_levels[1] - overlap_levels[2]) < 1.0, f"equal-power audio crossfade swelled or collapsed: {overlap_levels}")
        client.tool("project_config_update", {"projectPath": str(overlap_project), "clipTransitionStyle": "fade"}, 10)
        restored = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require(all(clip.get("overlapAfter", 0) == 0 for clip in restored.get("clips", [])), "switching away from crossfade did not clear structural overlaps")
        restored_zoom = restored.get("zooms", [])[-1]
        require(abs(restored_zoom["start"] - 1.7) < 0.03 and abs(restored_zoom["end"] - 2.2) < 0.03, f"zoom timing did not restore after overlap removal: {restored_zoom}")
        client.tool("project_undo", {"projectPath": str(overlap_project)}, 10)
        undone = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require(abs(undone["clips"][0].get("overlapAfter", 0) - 0.6) < 0.001, "undo did not restore crossfade overlap structure")
        client.tool("project_redo", {"projectPath": str(overlap_project)}, 10)
        redone = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require(all(clip.get("overlapAfter", 0) == 0 for clip in redone.get("clips", [])), "redo did not restore legacy non-overlap transition state")
        client.tool("clip_update", {"projectPath": str(overlap_project), "index": 0, "overlapAfter": 0.3}, 10)
        client.tool("project_config_update", {"projectPath": str(overlap_project), "padding": 120}, 10)
        customized = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require(abs(customized["clips"][0].get("overlapAfter", 0) - 0.3) < 0.001, "unrelated project edit rewrote a custom per-boundary overlap")
        require(customized["clips"][0].get("transitionAfter") == "crossfade", "positive direct overlap did not create a per-edge crossfade override")
        require(customized["settings"].get("clipTransitionStyle") == "fade", "per-edge overlap customization must not rewrite the project-wide transition default")
        customized_info = json.loads(client.tool("project_info", {"projectPath": str(overlap_project)}))
        require(abs(customized_info["duration"] - 2.7) < 0.03, f"custom overlap-aware duration incorrect: {customized_info}")

        client.tool("clip_update", {"projectPath": str(overlap_project), "index": 0, "transitionAfter": "cut"}, 10)
        boundary_cut_frame = work / "boundary-cut.png"
        client.tool("playback_capture_frame", {"projectPath": str(overlap_project), "time": 1.5, "outputPath": str(boundary_cut_frame)}, 20)
        client.tool("clip_update", {"projectPath": str(overlap_project), "index": 0, "transitionAfter": "flash", "transitionDurationAfter": 0.5}, 10)
        boundary_flash_frame = work / "boundary-flash.png"
        client.tool("playback_capture_frame", {"projectPath": str(overlap_project), "time": 1.5, "outputPath": str(boundary_flash_frame)}, 20)
        require(corner_luma(boundary_flash_frame) > corner_luma(boundary_cut_frame) * 1.18, "per-edge flash transition did not brighten the boundary frame")
        flash_customized = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require(flash_customized["clips"][0].get("overlapAfter", 0) == 0, "per-edge legacy transition did not clear structural overlap")
        require(flash_customized["clips"][0].get("transitionAfter") == "flash", "per-edge transition override was not persisted")
        require(abs(flash_customized["clips"][0].get("transitionDurationAfter", 0) - 0.5) < 0.001, "per-edge transition duration was not persisted")
        boundary_info = json.loads(client.tool("project_info", {"projectPath": str(overlap_project)}))
        require(abs(boundary_info["duration"] - 3.0) < 0.03, f"per-edge legacy transition incorrectly shortened the timeline: {boundary_info}")
        client.tool("project_config_update", {"projectPath": str(overlap_project), "padding": 110}, 10)
        padded_customized = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require(padded_customized["clips"][0].get("transitionAfter") == "flash", "unrelated project edit rewrote a custom per-edge transition")
        client.tool("clip_update", {"projectPath": str(overlap_project), "index": 0, "transitionAfter": "inherit"}, 10)
        inherited = json.loads(client.tool("project_get_contents", {"projectPath": str(overlap_project)}))
        require("transitionAfter" not in inherited["clips"][0] or inherited["clips"][0].get("transitionAfter") in (None, ""), "inherit did not clear the per-edge transition override")
        print("overlapping-crossfade/per-edge transitions ok (two-lane blend, equal-power audio, ripple-sync, undo/redo, custom overlap, per-edge flash/inherit, batch reset)")

        client.tool("project_config_update", {
            "projectPath": str(project), "deviceFrame": "macBook",
            "deviceFrameRotation": -8, "deviceFrameYaw": 0.45, "deviceFramePitch": 0.22,
        }, 10)
        perspective_frame = work / "perspective-device-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(perspective_frame)}, 20)
        require(perspective_frame.exists() and perspective_frame.stat().st_size > 1000, "perspective device frame was not captured")
        require(perspective_frame.read_bytes() != frame_path.read_bytes(), "device-frame perspective controls had no visual effect")
        client.tool("project_config_update", {
            "projectPath": str(project), "deviceFrameMotion": "orbit",
            "deviceFrameMotionAmount": 0.7, "deviceFrameMotionSpeed": 0.5,
        }, 10)
        motion_frame = work / "perspective-motion-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(motion_frame)}, 20)
        require(motion_frame.exists() and motion_frame.read_bytes() != perspective_frame.read_bytes(), "device-frame orbit motion had no visual effect")
        client.tool("project_config_update", {"projectPath": str(project), "deviceFrameMotion": "none"}, 10)
        print("device-frame-motion ok (orbit transform changed composed frame)")
        client.tool("project_config_update", {
            "projectPath": str(project), "deviceFrame": "none",
            "deviceFrameRotation": 0, "deviceFrameYaw": 0, "deviceFramePitch": 0,
        }, 10)
        print("perspective-device-frame ok (macBook, rotation/yaw/pitch)")

        stock_background_frames = []
        for style in ["studio", "forest", "neon", "monochrome", "paper", "waves"]:
            client.tool("project_config_update", {"projectPath": str(project), "backgroundStyle": style}, 10)
            style_frame = work / f"background-{style}.png"
            client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(style_frame)}, 20)
            require(style_frame.exists() and style_frame.stat().st_size > 1000, f"background style {style} did not render")
            stock_background_frames.append(style_frame.read_bytes())
        require(len(set(stock_background_frames)) == len(stock_background_frames), "procedural stock background styles are not visually distinct")
        client.tool("project_config_update", {"projectPath": str(project), "backgroundStyle": "gradient"}, 10)
        print("stock-backgrounds ok (6 procedural styles rendered distinct frames)")

        # One-click visual presets should produce coordinated deterministic looks rather
        # than merely changing a label. Render every original preset look and inspect the
        # strongest coordinated fields for two representative presets.
        visual_preset_frames = []
        visual_presets = ["paper-docs", "neon-launch", "forest-webinar", "mono-minimal", "waves-creator", "orbit-launch"]
        for preset in visual_presets:
            client.tool("project_config_update", {"projectPath": str(project), "visualPreset": preset}, 10)
            preset_frame = work / f"visual-preset-{preset}.png"
            client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(preset_frame)}, 20)
            require(preset_frame.exists() and preset_frame.stat().st_size > 1000, f"visual preset {preset} did not render")
            visual_preset_frames.append(preset_frame.read_bytes())
        require(len(set(visual_preset_frames)) == len(visual_preset_frames), "one-click visual presets are not visually distinct")
        document = json.loads(project_json.read_text())
        require(document["settings"]["visualPreset"] == "orbit-launch", "visual preset was not persisted")
        require(document["settings"]["deviceFrame"] == "macBook" and document["settings"]["deviceFrameMotion"] == "orbit", "orbit preset did not apply coordinated device motion")
        require(document["settings"]["clipTransitionStyle"] == "blur", "orbit preset did not apply coordinated transition styling")
        client.tool("project_config_update", {"projectPath": str(project), "visualPreset": "neon-launch"}, 10)
        document = json.loads(project_json.read_text())
        require(document["settings"]["cursorEmphasis"] == "halo" and document["settings"]["clickSoundStyle"] == "pop", "neon preset did not apply cursor/click styling")
        client.tool("project_config_update", {"projectPath": str(project), "visualPreset": "studio-dark"}, 10)
        print("visual-presets ok (6 coordinated original looks rendered distinctly)")

        client.tool("project_config_update", {"projectPath": str(project), "exportAspectRatio": "9:16", "exportResolution": "720p", "exportSmartVerticalReframe": True}, 10)
        vertical_frame = work / "vertical-frame.png"
        client.tool("playback_capture_frame", {"projectPath": str(project), "time": 0.6, "outputPath": str(vertical_frame)}, 20)
        vertical_probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=width,height", "-of", "json", str(vertical_frame)]))
        vertical_stream = vertical_probe["streams"][0]
        require((vertical_stream["width"], vertical_stream["height"]) == (720, 1280), f"unexpected smart vertical frame dimensions: {vertical_stream}")
        print("smart-vertical-reframe ok (720x1280, cursor-follow crop)")

        client.tool("project_config_update", {
            "projectPath": str(project),
            "cursorScale": 1.6,
            "cursorSmoothingAmount": 0.85,
            "cursorCustomImagePath": str(cursor_png),
            "cursorHotspotX": 0.12,
            "cursorHotspotY": 0.12,
            "clickEffectStyle": "pulse",
            "clickSoundsEnabled": True,
            "clickSoundStyle": "pop",
            "clickSoundCustomPath": str(click_sample),
            "clickSoundVolume": 1.2,
            "exportAspectRatio": "16:9",
            "exportResolution": "720p",
            "exportFrameRate": 30,
            "exportCodec": "h264",
            "exportQuality": "high",
            "exportBitrateMbps": 3,
            "exportAudioBitrateKbps": 160,
            "exportKeyframeSeconds": 2,
            "exportHardwareAcceleration": True,
            "exportWidth": 0,
            "exportHeight": 0,
        }, 10)
        estimate = json.loads(client.tool("export_estimate", {"projectPath": str(project)}, 20))
        require((estimate["width"], estimate["height"]) == (1280, 720), f"unexpected export estimate dimensions: {estimate}")
        require(estimate["videoBitrate"] == 3_000_000, "manual export bitrate was not honored")
        print("export-settings/estimate ok")

        output = work / "export.mp4"
        export_started = time.time()
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(output)}, 60)
        export_seconds = time.time() - export_started
        probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "format=duration:stream=codec_type,codec_name,width,height,r_frame_rate", "-of", "json", str(output)]))
        duration = float(probe["format"]["duration"])
        video = next(stream for stream in probe["streams"] if stream["codec_type"] == "video")
        require(duration > 1.0, f"export duration too short: {duration}")
        require((video["width"], video["height"]) == (1280, 720), f"unexpected export dimensions: {video}")
        require(video["codec_name"] == "h264", f"unexpected export codec: {video}")
        print(f"export ok ({duration:.2f}s media, {export_seconds:.1f}s render, {video['width']}x{video['height']} {video['codec_name']})")

        def mean_volume_db(path):
            result = subprocess.run([FFMPEG, "-hide_banner", "-i", str(path), "-af", "volumedetect", "-f", "null", "-"], capture_output=True, text=True, check=True)
            matched = re.search(r"mean_volume:\s*(-?\d+(?:\.\d+)?) dB", result.stderr)
            require(matched, f"ffmpeg volumedetect did not report mean volume for {path}")
            return float(matched.group(1))

        def mean_volume_db_window(path, start, duration):
            result = subprocess.run([FFMPEG, "-hide_banner", "-ss", str(start), "-t", str(duration), "-i", str(path), "-af", "volumedetect", "-f", "null", "-"], capture_output=True, text=True, check=True)
            matched = re.search(r"mean_volume:\s*(-?\d+(?:\.\d+)?) dB", result.stderr)
            require(matched, f"ffmpeg volumedetect did not report mean volume for {path}")
            return float(matched.group(1))

        client.tool("clip_update", {"projectPath": str(project), "index": 0, "volume": 0}, 10)
        client.tool("clip_update", {"projectPath": str(project), "index": 1, "volume": 0}, 10)
        client.tool("audio_add", {"projectPath": str(project), "mediaPath": str(music_sample), "sourceStart": 0, "sourceEnd": 3, "insertAt": 0, "volume": 0.8, "kind": "music"}, 10)
        client.tool("audio_add", {"projectPath": str(project), "mediaPath": str(voiceover_sample), "sourceStart": 0, "sourceEnd": 1, "insertAt": 1.2, "volume": 1, "kind": "voiceover"}, 10)
        client.tool("project_config_update", {
            "projectPath": str(project), "audioDuckingEnabled": True,
            "audioDuckingLevel": 0.2, "audioDuckingAttack": 0.05,
            "audioDuckingRelease": 0.1, "audioDuckingHold": 0.02,
        }, 10)
        client.tool("audio_update", {"projectPath": str(project), "index": 0, "volumeKeyframes": [
            {"time": 2.35, "volume": 1},
            {"time": 2.8, "volume": 0.05},
        ]}, 10)
        ducking_output = work / "export-audio-ducked.mp4"
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(ducking_output)}, 60)
        music_before_voice = mean_volume_db_window(ducking_output, 0.25, 0.55)
        music_during_voice = mean_volume_db_window(ducking_output, 1.65, 0.30)
        music_late_automation = mean_volume_db_window(ducking_output, 2.82, 0.16)
        require(music_before_voice - music_during_voice > 8, f"automatic ducking did not lower music enough ({music_before_voice:.1f} vs {music_during_voice:.1f})")
        require(music_before_voice - music_late_automation > 12, f"volume keyframes did not lower music enough ({music_before_voice:.1f} vs {music_late_automation:.1f})")
        document = json.loads(project_json.read_text())
        require(len(document["audioSegments"][0].get("volumeKeyframes", [])) == 2, "volume automation keyframes were not persisted")
        client.tool("audio_remove", {"projectPath": str(project), "index": 1}, 10)
        client.tool("audio_remove", {"projectPath": str(project), "index": 0}, 10)
        client.tool("clip_update", {"projectPath": str(project), "index": 0, "volume": 1}, 10)
        client.tool("clip_update", {"projectPath": str(project), "index": 1, "volume": 1}, 10)
        client.tool("project_config_update", {"projectPath": str(project), "audioDuckingEnabled": False}, 10)
        print("audio-ducking/automation ok (voiceover activity lowered music, keyframes persisted/rendered)")
        original_mean_volume = mean_volume_db(output)
        client.tool("project_config_update", {
            "projectPath": str(project), "audioLoudnessNormalizationEnabled": True,
            "audioLoudnessTargetLUFS": -8, "audioNoiseReductionStrength": 0.55,
        }, 10)
        mastered_output = work / "export-audio-mastered.mp4"
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(mastered_output)}, 60)
        mastered_mean_volume = mean_volume_db(mastered_output)
        require(mastered_mean_volume > original_mean_volume + 5, f"loudness mastering did not raise program level enough ({mastered_mean_volume:.1f} vs {original_mean_volume:.1f})")
        mastered_probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=codec_type,codec_name", "-of", "json", str(mastered_output)]))
        require(any(stream.get("codec_type") == "audio" and stream.get("codec_name") == "aac" for stream in mastered_probe["streams"]), "mastered export lost its AAC audio stream")
        client.tool("project_config_update", {
            "projectPath": str(project), "audioLoudnessNormalizationEnabled": False,
            "audioLoudnessTargetLUFS": -14, "audioNoiseReductionStrength": 0,
        }, 10)
        print("audio-mastering ok (loudness raised measured program level, noise-reduction chain accepted)")
        chapters = output.with_suffix(".chapters.txt")
        require(chapters.exists() and "00:01 Marker 1" in chapters.read_text(), "chapter sidecar was not written")
        print("chapter-sidecar ok")

        cursor_raw = work / "cursor.rgba"
        run([FFMPEG, "-hide_banner", "-loglevel", "error", "-ss", "0.6", "-i", str(output), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-y", str(cursor_raw)], 30)
        pixels = cursor_raw.read_bytes()
        red_cursor_pixels = sum(1 for index in range(0, len(pixels) - 4, 16) if pixels[index] > 170 and pixels[index + 1] < 100 and pixels[index + 2] < 130)
        require(red_cursor_pixels > 12, f"custom cursor pixels were not visible in export ({red_cursor_pixels})")
        print("custom-cursor ok (packaged asset rendered)")

        click_window = work / "click-window.wav"
        baseline_window = work / "click-baseline.wav"
        run([FFMPEG, "-hide_banner", "-loglevel", "error", "-ss", "0.965", "-t", "0.09", "-i", str(output), "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-y", str(click_window)], 20)
        run([FFMPEG, "-hide_banner", "-loglevel", "error", "-ss", "0.50", "-t", "0.09", "-i", str(output), "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-y", str(baseline_window)], 20)
        import wave
        def pcm_rms(path):
            with wave.open(str(path), "rb") as wav:
                frames = wav.readframes(wav.getnframes())
                width = wav.getsampwidth()
            if width == 2:
                values = struct.unpack("<" + "h" * (len(frames) // 2), frames)
                scale = 32768.0
            else:
                values = frames
                scale = 255.0
            return math.sqrt(sum((value / scale) ** 2 for value in values) / max(1, len(values)))
        click_rms = pcm_rms(click_window)
        baseline_rms = pcm_rms(baseline_window)
        require(click_rms > max(0.006, baseline_rms * 2.5), f"custom click sample was not audible (click {click_rms:.5f}, baseline {baseline_rms:.5f})")
        print("click-sound-pack ok (custom sample packaged/mixed)")

        client.tool("project_config_update", {
            "projectPath": str(project), "deviceFrame": "macBook",
            "deviceFrameRotation": -8, "deviceFrameYaw": 0.45, "deviceFramePitch": 0.22,
            # Force the AVAssetWriter software-H.264 path in one real export.
            # Encoder validation differs from hardware VideoToolbox and has
            # rejected compression keys that the hardware path accepts.
            "exportHardwareAcceleration": False,
        }, 10)
        perspective_output = work / "export-perspective.mp4"
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(perspective_output)}, 60)
        perspective_probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=codec_type,width,height", "-of", "json", str(perspective_output)]))
        perspective_video = next(stream for stream in perspective_probe["streams"] if stream["codec_type"] == "video")
        require((perspective_video["width"], perspective_video["height"]) == (1280, 720), f"unexpected perspective export dimensions: {perspective_video}")
        require(perspective_output.stat().st_size > 1000, "perspective export is unexpectedly small")
        client.tool("project_config_update", {
            "projectPath": str(project), "deviceFrame": "none",
            "deviceFrameRotation": 0, "deviceFrameYaw": 0, "deviceFramePitch": 0,
            "exportHardwareAcceleration": True,
        }, 10)
        print("perspective-device-export ok (MacBook rotated through software H.264 in real export)")

        batch_dir = work / "batch"
        batch = json.loads(client.tool("export_batch", {"projectPath": str(project), "outputDirectory": str(batch_dir), "baseName": "smoke", "formats": ["mp4", "hevc", "webm", "apng"]}, 180))
        require(batch.get("count") == 4, f"batch export returned unexpected result: {batch}")
        batch_codecs = []
        for output_name in batch.get("outputs", []):
            probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height", "-of", "json", output_name]))
            video = next(stream for stream in probe["streams"] if stream["codec_type"] == "video")
            require((video["width"], video["height"]) == (1280, 720), f"unexpected batch dimensions: {video}")
            batch_codecs.append(video["codec_name"])
        require(sorted(batch_codecs) == ["apng", "h264", "hevc", "vp9"], f"unexpected batch codecs: {batch_codecs}")
        print("batch-export ok (mp4+hevc+webm+apng, shared delivery master)")

        client.tool("project_config_update", {
            "projectPath": str(project), "exportQuality": "draft",
            "audioLoudnessNormalizationEnabled": True, "audioLoudnessTargetLUFS": -10,
            "audioNoiseReductionStrength": 0.4,
        }, 10)
        mastered_webm = work / "export-audio-mastered.webm"
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(mastered_webm), "format": "webm"}, 120)
        webm_probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=codec_type,codec_name", "-of", "json", str(mastered_webm)]))
        require(any(stream.get("codec_type") == "audio" and stream.get("codec_name") == "opus" for stream in webm_probe["streams"]), f"mastered WebM lost its Opus audio stream: {webm_probe}")
        webm_mean_volume = mean_volume_db(mastered_webm)
        require(webm_mean_volume > -45, f"mastered WebM audio is unexpectedly silent: {webm_mean_volume:.1f} dB")
        client.tool("project_config_update", {
            "projectPath": str(project), "exportQuality": "high",
            "audioLoudnessNormalizationEnabled": False, "audioLoudnessTargetLUFS": -14,
            "audioNoiseReductionStrength": 0,
        }, 10)
        print("webm-audio-mastering ok (Opus preserved after final mastering pass)")

        client.tool("project_config_update", {"projectPath": str(project), "exportEncoder": "x264-2pass"}, 10)
        x264_output = work / "export-x264.mp4"
        client.tool("project_export", {"projectPath": str(project), "outputPath": str(x264_output)}, 210)
        x264_probe = json.loads(run([FFPROBE, "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height,avg_frame_rate,bit_rate", "-of", "json", str(x264_output)]))
        x264_video = next(stream for stream in x264_probe["streams"] if stream["codec_type"] == "video")
        require(x264_video["codec_name"] == "h264" and x264_video["avg_frame_rate"] == "30/1", f"unexpected x264 output: {x264_video}")
        require(int(x264_video.get("bit_rate", "0")) > 2_400_000, f"two-pass bitrate target was not approached: {x264_video}")
        client.tool("project_config_update", {"projectPath": str(project), "exportEncoder": "automatic"}, 10)
        print("x264-two-pass ok (manual bitrate, software encode)")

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

        configured = json.loads(client.tool("share_destination_configure", {
            "name": "Smoke webhook",
            "url": f"http://127.0.0.1:{webhook_port}/upload",
            "responseURLPath": "result.url",
            "headers": {"X-OpenStudio-Test": "smoke"},
        }, 10))
        require(configured.get("name") == "Smoke webhook", "share destination was not configured")
        listed = json.loads(client.tool("share_destination_list", {}, 10))
        require(len(listed.get("destinations", [])) == 1, "share destination list missing webhook")
        require(len(listed.get("plugins", [])) == 1, "share destination list missing executable plugin")
        uploaded = json.loads(client.tool("share_upload_destination", {"mediaPath": str(source), "destination": "Smoke webhook"}, 30))
        require(uploaded.get("url") == "https://uploads.example.test/two-video-audio.mp4", f"webhook upload did not return response URL: {uploaded}")
        require(webhook_header_ok["value"], "webhook custom header was not sent")
        require(webhook_received.exists() and webhook_received.stat().st_size == source.stat().st_size, "webhook multipart file payload mismatch")
        plugin_result = json.loads(client.tool("share_upload_destination", {"mediaPath": str(source), "destination": "local_copy"}, 30))
        copied = work / "plugin-output" / source.name
        require(plugin_result.get("backend") == "executable-plugin" and copied.exists(), f"share plugin upload failed: {plugin_result}")
        require(copied.stat().st_size == source.stat().st_size, "share plugin copied file size mismatch")
        print("direct-share-destinations ok (multipart webhook + executable plugin)")
    finally:
        client.close()
        webhook_server.shutdown()
        webhook_server.server_close()
        share_server.terminate()
        try:
            share_server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            share_server.kill()

    if os.environ.get("OPENSTUDIO_SMOKE_KEEP_WORKDIR") == "1":
        print(f"smoke workdir preserved at {work}")
    else:
        # Successful smoke media is reproducible and can be hundreds of
        # megabytes. Clean it by default so repeated CI/local verification does
        # not fill the small disk of a development machine; failures still keep
        # their workdir for diagnosis because this line is never reached.
        shutil.rmtree(work, ignore_errors=True)

    print("SMOKE TEST PASSED")


if __name__ == "__main__":
    main()
