#!/usr/bin/env python3
"""Drive the real native macOS UI with synthetic CG events.

The probe intentionally uses the shipping executable rather than a mocked view
model. It loads an open-footage project, clicks controls by deterministic window
coordinates, verifies observable StudioState changes through the opt-in probe
report, and captures the resulting windows for visual/adaptive review.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "OpenStudioNative.app" / "Contents" / "MacOS" / "OpenStudioNative"
HELPER_SOURCE = ROOT / "Scripts" / "ui_event_helper.swift"
MEDIA_URL = "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_2MB.mp4"


def run(command, timeout=30, check=True):
    result = subprocess.run(command, text=True, capture_output=True, timeout=timeout)
    if check and result.returncode != 0:
        raise RuntimeError(f"{command}: {result.stderr or result.stdout}")
    return result


def download_media(path):
    bundled = ROOT / "assets" / "media" / "big-buck-bunny-720-10s.mp4"
    if bundled.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(bundled, path)
        return
    if path.exists() and path.stat().st_size > 100_000:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(MEDIA_URL, headers={"User-Agent": "Mozilla/5.0 OpenStudioNative-UI-Probe"})
    with urllib.request.urlopen(request, timeout=30) as response, path.open("wb") as output:
        while True:
            chunk = response.read(1024 * 256)
            if not chunk:
                break
            output.write(chunk)
    if path.stat().st_size < 100_000:
        raise RuntimeError("downloaded Big Buck Bunny fixture is unexpectedly small")


class UIProbe:
    def __init__(self, work):
        self.work = Path(work)
        self.helper = self.work / "ui-event-helper"
        self.report_path = self.work / "report.json"
        self.log = []
        self.process = None
        self.window = None
        self.content_top = 0
        self.content_left = 0
        self.width = 1440
        self.height = 900
        run(["swiftc", "-O", str(HELPER_SOURCE), "-o", str(self.helper)], 60)

    def helper_cmd(self, *args, timeout=10):
        return run([str(self.helper), *map(str, args)], timeout).stdout.strip()

    def launch(self, project=None, width=1440, height=900, empty=False):
        self.stop()
        try:
            self.report_path.unlink()
        except FileNotFoundError:
            pass
        self.width = width
        self.height = height
        args = [str(APP), "--ui-size", f"{width}x{height}", "--ui-probe-report", str(self.report_path)]
        if project and not empty:
            args += ["--open", str(project)]
        self.process = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.wait_for_window()
        self.helper_cmd("activate", self.process.pid)
        time.sleep(0.8)

    def stop(self):
        if self.process and self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.process = None

    def refresh_window(self):
        if not self.process or self.process.poll() is not None:
            return False
        try:
            windows = json.loads(self.helper_cmd("windows", self.process.pid) or "[]")
        except Exception:
            return False
        candidates = [w for w in windows if w.get("width", 0) >= 600 and w.get("height", 0) >= 400 and w.get("layer", 999) == 0]
        if candidates:
            self.window = max(candidates, key=lambda w: w.get("width", 0) * w.get("height", 0))
            return True
        return False

    def wait_for_window(self):
        deadline = time.time() + 15
        while time.time() < deadline:
            if not self.process or self.process.poll() is not None:
                raise RuntimeError("application exited during UI probe launch")
            if self.refresh_window():
                return
            time.sleep(0.3)
        raise TimeoutError("editor window did not appear")

    def report(self, required=False):
        deadline = time.time() + (3 if required else 0.4)
        while True:
            try:
                return json.loads(self.report_path.read_text())
            except Exception:
                if time.time() >= deadline:
                    if required:
                        raise TimeoutError("probe report was not written")
                    return {}
                time.sleep(0.15)

    def geometry(self):
        self.refresh_window()
        report = self.report()
        frame_height = float(self.window.get("height", self.height))
        content_height = float(report.get("contentHeight") or self.height)
        chrome_top = max(0.0, frame_height - content_height)
        self.content_left = float(self.window.get("x", 0))
        self.content_top = float(self.window.get("y", 0)) + chrome_top
        if float(report.get("contentWidth") or 0) >= 600:
            self.width = float(report.get("contentWidth"))
        if content_height >= 400:
            self.height = content_height
        return report

    def point(self, x, y):
        return self.content_left + x, self.content_top + y

    def click(self, x, y, label):
        self.geometry()
        gx, gy = self.point(x, y)
        output = self.helper_cmd("click", gx, gy)
        self.log.append({"action": "click", "label": label, "x": round(gx, 1), "y": round(gy, 1), "output": output})
        time.sleep(0.45)

    def key(self, keycode, *modifiers, label):
        output = self.helper_cmd("key", keycode, *modifiers)
        self.log.append({"action": "key", "label": label, "output": output})
        time.sleep(0.25)

    def scroll_rail(self, amount):
        self.geometry()
        x, y = self.point(100 if self.width >= 1120 else 39, min(self.height - 80, 700))
        output = self.helper_cmd("scroll", x, y, amount)
        self.log.append({"action": "scroll", "amount": amount, "output": output})
        time.sleep(0.25)

    def screenshot(self, name):
        output = self.work / name
        # Prefer the app's permission-free self-capture fallback. It is requested
        # through a tiny file consumed by the probe-report timer.
        try:
            output.unlink()
        except FileNotFoundError:
            pass
        (self.work / "screenshot-request.txt").write_text(name)
        deadline = time.time() + 3.5
        while time.time() < deadline and (not output.exists() or output.stat().st_size == 0):
            time.sleep(0.15)
        if output.exists() and output.stat().st_size > 5_000:
            return output
        window_id = int(self.window.get("id", 0))
        result = run(["/usr/sbin/screencapture", "-x", f"-l{window_id}", str(output)], 20, check=False)
        if result.returncode != 0 or not output.exists() or output.stat().st_size < 5_000:
            result = run(["/usr/sbin/screencapture", "-x", str(output)], 20, check=False)
        if result.returncode != 0 or not output.exists():
            raise RuntimeError(f"screencapture failed for {name}: {result.stderr or result.stdout}")
        return output

    def assert_change(self, key, before, action, label, timeout=4):
        action()
        deadline = time.time() + timeout
        while time.time() < deadline:
            after = self.report()
            if after.get(key) != before.get(key):
                self.log.append({"assertion": label, "key": key, "before": before.get(key), "after": after.get(key), "passed": True})
                return after
            time.sleep(0.2)
        after = self.report()
        self.log.append({"assertion": label, "key": key, "before": before.get(key), "after": after.get(key), "passed": False})
        raise AssertionError(f"{label}: {key} did not change ({before.get(key)} -> {after.get(key)})")

    def click_and_assert_count(self, key, x, y, label):
        before = self.report(required=True)
        return self.assert_change(key, before, lambda: self.click(x, y, label), label)

    def probe_editor(self):
        report = self.report(required=True)
        self.geometry()
        if not report.get("canEdit"):
            raise AssertionError(f"fixture project did not become editable: {report}")
        self.screenshot("probe-main.png")

        # Playback transport: click the real custom play control and verify the
        # player state, then pause again. This also catches duplicate native
        # transport chrome because that overlay would steal the click.
        self.assert_change("isPlaying", report, lambda: self.click(self.playback_button_x(), self.height - 216, "play"), "play click")
        time.sleep(0.7)
        playing = self.report(required=True)
        self.assert_change("isPlaying", playing, lambda: self.click(self.playback_button_x(), self.height - 216, "pause"), "pause click")
        if self.report(required=True).get("currentTime", 0) <= 0.01:
            raise AssertionError("playback time did not advance after play click")

        # Preview focus is icon-only, so this is both an icon/accessibility and
        # layout-state test.
        before = self.report(required=True)
        focus_x = self.width - 235
        self.assert_change("previewFocusMode", before, lambda: self.click(focus_x, 29, "focus preview"), "focus-preview click")
        self.screenshot("probe-focus.png")
        focused = self.report(required=True)
        self.assert_change("previewFocusMode", focused, lambda: self.click(focus_x, 29, "leave focus preview"), "leave-focus-preview click")

        # Move the playhead into media, split through the rail, then heal the
        # boundary through the adjacent rail command.
        for _ in range(3):
            self.key(124, "shift", label="step one second forward")
        rail_x = 99
        self.click_and_assert_count("clipCount", rail_x, 486, "rail split")
        self.click_and_assert_count("clipCount", rail_x, 548, "rail heal")

        # Upper layer controls are visible without scrolling in the deterministic
        # 1440×900 probe window. Fixture already contains one item of several of
        # these kinds, so count increments prove the actual button action ran.
        self.click_and_assert_count("zoomCount", rail_x, 610, "rail add zoom")

        # Save-overwrite is safe in this fixture because --open supplied a real
        # package URL. After the zoom insertion it must clear the dirty state
        # without presenting a save panel.
        before = self.report(required=True)
        self.click(99, 322, "rail save")
        deadline = time.time() + 4
        while time.time() < deadline and self.report(required=True).get("hasUnsavedChanges", True):
            time.sleep(0.2)
        if self.report(required=True).get("hasUnsavedChanges", True):
            raise AssertionError("rail save click did not clear the dirty project state")

        self.click(rail_x, 672, "rail automatic zoom")
        self.click_and_assert_count("cameraLayoutCount", rail_x, 768, "rail camera")
        self.click_and_assert_count("maskCount", rail_x, 830, "rail mask")
        self.click_and_assert_count("cursorSegmentCount", rail_x, 892, "rail cursor")

        # Reveal the lower rail and click the remaining creation controls. The
        # exact scroll amount is deliberately generous: at the end stop SwiftUI
        # clamps the scroll position, making the bottom layout deterministic.
        for _ in range(14):
            self.scroll_rail(-8)
        bottom = self.height
        lower_positions = {
            "captionCount": (bottom - 510, "rail caption"),
            "shortcutCount": (bottom - 448, "rail shortcut keys"),
            "titleCardCount": (bottom - 386, "rail title"),
            "annotationCount": (bottom - 324, "rail callout"),
        }
        for key, (y, label) in lower_positions.items():
            self.click_and_assert_count(key, rail_x, y, label)
        # Arrow and spotlight share annotationCount; assert only that the count
        # increases across the pair because either one can consume the first hit.
        before_annotations = self.report(required=True).get("annotationCount", 0)
        self.click(rail_x, bottom - 262, "rail arrow")
        self.click(rail_x, bottom - 200, "rail spotlight")
        if self.report(required=True).get("annotationCount", 0) < before_annotations + 2:
            raise AssertionError("arrow/spotlight rail clicks did not add both annotations")

        # Timeline magnification controls are compact icon buttons; use both and
        # require the model value to move in the correct direction.
        before = self.report(required=True)
        timeline_right = self.width - (304 if self.width >= 1240 else 264) - 14
        zoom_in_x = timeline_right - 7
        zoom_out_x = zoom_in_x - 104
        self.assert_change("timelineMagnification", before, lambda: self.click(zoom_in_x, self.height - 174, "timeline zoom in"), "timeline-zoom-in click")
        enlarged = self.report(required=True)
        if enlarged.get("timelineMagnification", 1) <= before.get("timelineMagnification", 1):
            raise AssertionError("timeline zoom-in did not increase magnification")
        self.assert_change("timelineMagnification", enlarged, lambda: self.click(zoom_out_x, self.height - 174, "timeline zoom out"), "timeline-zoom-out click")

        # Keyboard coverage: split uses Cmd+B and undo/redo use the native menu
        # equivalents, while remaining safe outside text fields.
        before = self.report(required=True)
        self.assert_change("clipCount", before, lambda: self.key(11, "command", label="command-b split"), "command-b split")
        split_state = self.report(required=True)
        self.assert_change("clipCount", split_state, lambda: self.key(6, "command", label="command-z undo"), "command-z undo")
        undone = self.report(required=True)
        self.assert_change("clipCount", undone, lambda: self.key(6, "command", "shift", label="command-shift-z redo"), "command-shift-z redo")

        self.screenshot("probe-after-clicks.png")
        final = self.report(required=True)
        if final.get("lastError"):
            raise AssertionError(f"UI probe surfaced application error: {final['lastError']}")
        return final

    def central_x(self):
        rail = 78 if self.width < 1120 else 198
        inspector = 264 if self.width < 1240 else 304
        return rail + (self.width - rail - inspector) / 2

    def playback_button_x(self):
        rail = 78 if self.width < 1120 else 198
        inspector = 264 if self.width < 1240 else 304
        center_width = self.width - rail - inspector
        capsule_width = min(570, max(240, center_width - 60))
        capsule_left = rail + (center_width - capsule_width) / 2
        return capsule_left + 31

    def write_summary(self, path, final):
        payload = {"final": final, "window": self.window, "log": self.log}
        Path(path).write_text(json.dumps(payload, indent=2, sort_keys=True))


def main():
    work = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(tempfile.mkdtemp(prefix="openstudio-ui-probe-"))
    work.mkdir(parents=True, exist_ok=True)
    media = work / "big-buck-bunny.mp4"
    project = work / "ui-fixture.openstudio"
    download_media(media)
    fixture = run([sys.executable, str(ROOT / "Scripts" / "create_ui_fixture.py"), str(media), str(project)], 90)
    print(fixture.stdout.strip())

    probe = UIProbe(work)
    try:
        probe.launch(project=project, width=1440, height=900)
        final = probe.probe_editor()
        probe.stop()

        # Independent launches verify the adaptive breakpoints in the real AppKit
        # layout rather than relying on static width calculations.
        probe.launch(project=project, width=980, height=640)
        time.sleep(1.0)
        probe.geometry()
        probe.screenshot("probe-compact.png")
        compact = probe.report(required=True)
        probe.stop()

        probe.launch(project=project, width=1240, height=760)
        time.sleep(1.0)
        probe.geometry()
        probe.screenshot("probe-medium.png")
        probe.stop()

        probe.launch(project=None, width=1440, height=900, empty=True)
        time.sleep(1.0)
        probe.geometry()
        probe.screenshot("probe-empty.png")
        probe.stop()

        probe.write_summary(work / "ui-probe-summary.json", {**final, "compact": compact})
        print("native-ui-probe ok")
    finally:
        probe.stop()


if __name__ == "__main__":
    main()
