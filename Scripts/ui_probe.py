#!/usr/bin/env python3
"""Drive the real native macOS UI with synthetic CG events.

The probe intentionally uses the shipping executable rather than a mocked view
model. It loads an open-footage project, clicks controls by deterministic window
coordinates, verifies observable StudioState changes through the opt-in probe
report, and captures the resulting windows for visual/adaptive review.
"""
import json
import os
import shlex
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



def verify_external_video_pixels(path):
    try:
        from PIL import Image
    except ImportError as exc:
        raise AssertionError("Pillow is required to validate captured preview pixels") from exc
    image = Image.open(path).convert("RGB")
    width, height = image.size
    crop = image.crop((int(width * 0.34), int(height * 0.20), int(width * 0.64), int(height * 0.52)))
    if crop.width == 0 or crop.height == 0:
        raise AssertionError("external preview capture crop was empty")
    # Histograms run in Pillow's C implementation. Per-pixel Python loops were
    # taking tens of seconds on Intel CI runners before the first UI click.
    from PIL import ImageStat
    average_luma = ImageStat.Stat(crop.convert("L")).mean[0]
    histogram = crop.convert("HSV").histogram()
    saturation = histogram[256:512]
    colored = sum(saturation[19:])
    ratio = colored / (crop.width * crop.height)
    if average_luma < 12 or ratio < 0.015:
        raise AssertionError(f"external preview capture appears blank/colorless: luma={average_luma:.2f}, coloredRatio={ratio:.4f}")

class UIProbe:
    def __init__(self, work):
        self.work = Path(work)
        self.helper = self.work / "ui-event-helper"
        self.report_path = self.work / "report.json"
        self.log = []
        self.deferred_failures = []
        self.process = None
        self.window = None
        self.content_top = 0
        self.content_left = 0
        self.width = 1440
        self.height = 900
        run(["swiftc", "-O", str(HELPER_SOURCE), "-o", str(self.helper)], 60)
        self.screen_width = None
        self.screen_height = None
        try:
            screens = json.loads(run([str(self.helper), "screens"], 10).stdout.strip() or "[]")
            if screens:
                self.screen_width = float(screens[0].get("width", 0)) or None
                self.screen_height = float(screens[0].get("height", 0)) or None
        except Exception:
            pass
        self.configure_event_permission_route()

    def helper_cmd(self, *args, timeout=10):
        if getattr(self, "events_via_osascript", False) and args and args[0] in {"click", "double-click", "drag", "scroll", "key", "type"}:
            return self.helper_cmd_via_osascript(*args, timeout=timeout)
        return run([str(self.helper), *map(str, args)], timeout).stdout.strip()

    def helper_cmd_via_osascript(self, *args, timeout=10):
        shell_command = shlex.join([str(self.helper), *map(str, args)])
        escaped = shell_command.replace("\\", "\\\\").replace('"', '\\"')
        result = run(["osascript", "-e", f'do shell script "{escaped}"'], timeout + 5)
        return result.stdout.strip()

    def configure_event_permission_route(self):
        # Accessibility and event-posting consent are separate TCC services on
        # modern macOS. GitHub's runner usually trusts osascript/System Events;
        # when the raw helper is not trusted for posting, routing the same helper
        # through osascript preserves real CG events instead of weakening the test.
        try:
            direct = run([str(self.helper), "postaccess"], 10, check=False).stdout.strip()
        except Exception:
            direct = "error"
        try:
            wrapped = self.helper_cmd_via_osascript("postaccess", timeout=10)
        except Exception:
            wrapped = "error"
        self.events_via_osascript = direct != "true" and wrapped == "true"
        self.log.append({"action": "event-permission-probe", "direct": direct, "viaOsascript": wrapped, "useOsascript": self.events_via_osascript})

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
        self.process_output_path = self.work / "openstudio-process.log"
        self.process_output = open(self.process_output_path, "w", encoding="utf-8")
        environment = dict(os.environ)
        environment["OPENSTUDIO_CAPTURE_DEBUG"] = "1"
        self.process = subprocess.Popen(args, stdout=self.process_output, stderr=subprocess.STDOUT, text=True, env=environment)
        self.wait_for_window()
        activation = self.helper_cmd("activate", self.process.pid)
        self.log.append({"action": "activate", "output": activation})
        # Directly launched executables are not always frontmost on macOS CI.
        # AppleScript activation is independent of the CGEvent helper trust path.
        subprocess.run(["osascript", "-e", 'tell application "OpenStudioNative" to activate'], capture_output=True, timeout=5)
        time.sleep(0.8)

    def stop(self):
        if getattr(self, "process_output", None):
            self.process_output.close()
            self.process_output = None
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

    def move_window_x(self, x):
        if not self.process or self.process.poll() is not None or not self.window:
            return False
        output = self.helper_cmd("axmove", self.process.pid, x, self.window.get("y", 0))
        self.log.append({"action": "axmove", "x": round(float(x), 1), "output": output})
        time.sleep(0.25)
        self.refresh_window()
        return output == "true"

    def ensure_local_x_visible(self, local_x):
        if not self.screen_width or self.width <= self.screen_width - 2:
            return False
        global_x = self.content_left + local_x
        if 6 <= global_x <= self.screen_width - 6:
            return False
        target_window_x = 0 if local_x < self.width / 2 else self.screen_width - self.width
        if abs(target_window_x - self.content_left) < 2:
            return False
        moved = self.move_window_x(target_window_x)
        self.geometry()
        return moved

    def click(self, x, y, label):
        self.geometry()
        self.ensure_local_x_visible(x)
        gx, gy = self.point(x, y)
        output = self.helper_cmd("click", gx, gy)
        time.sleep(0.45)
        hit_test = self.report().get("lastMouseHitTest", "")
        self.log.append({"action": "click", "label": label, "x": round(gx, 1), "y": round(gy, 1), "output": output, "hitTest": hit_test})


    def right_click(self, x, y, label):
        self.geometry()
        self.ensure_local_x_visible(x)
        gx, gy = self.point(x, y)
        output = self.helper_cmd("right-click", gx, gy)
        self.log.append({"action": "right-click", "label": label, "x": round(gx, 1), "y": round(gy, 1), "output": output})
        time.sleep(0.55)

    def raw_windows(self):
        try:
            return json.loads(self.helper_cmd("windows", self.process.pid) or "[]")
        except Exception:
            return []

    def raw_window_count(self):
        try:
            return len(json.loads(self.helper_cmd("windows", self.process.pid) or "[]"))
        except Exception:
            return -1

    def document_duration(self, report=None):
        current = report or self.report(required=True)
        return float(current.get("timelineDocumentDuration") or current.get("duration", 0))

    def wait_for_composition_settled(self, label, timeout=8):
        # Timeline model mutations are immediate, while the AV composition and
        # SwiftUI lane layout catch up asynchronously. Starting the next small
        # 12px lane drag during that rebuild can cancel the gesture before the
        # first callback. Wait for the player duration to converge back to the
        # document duration, then allow one layout frame to settle.
        deadline = time.time() + timeout
        last = self.report(required=True)
        while time.time() < deadline:
            last = self.report(required=True)
            expected = self.document_duration(last)
            if expected > 0 and abs(float(last.get("duration", 0)) - expected) < 0.08:
                time.sleep(0.35)
                return last
            time.sleep(0.2)
        raise AssertionError(f"composition did not settle after {label}: player duration {last.get('duration')}, document duration {self.document_duration(last)}")

    def ax_center_local(self, query, occurrence=0):
        elements = self.axfind(query)
        if not elements:
            return None
        elements = sorted(elements, key=lambda item: (float(item.get("x", 0)), float(item.get("y", 0))))
        element = elements[min(occurrence, len(elements) - 1)]
        gx = float(element["x"]) + float(element["width"]) / 2
        gy = float(element["y"]) + float(element["height"]) / 2
        return gx - self.content_left, gy - self.content_top

    def drag(self, x1, y1, x2, y2, label):
        self.geometry()
        self.ensure_local_x_visible((x1 + x2) / 2)
        gx1, gy1 = self.point(x1, y1)
        gx2, gy2 = self.point(x2, y2)
        output = self.helper_cmd("drag", gx1, gy1, gx2, gy2, timeout=15)
        self.log.append({"action": "drag", "label": label, "from": [round(gx1, 1), round(gy1, 1)], "to": [round(gx2, 1), round(gy2, 1)], "output": output})
        time.sleep(0.75)

    def system_events_click_menu_item(self, menu_title, item_title, label):
        script = (
            'tell application "System Events"\n'
            'tell process "OpenStudioNative"\n'
            f'click menu item "{item_title}" of menu 1 of menu bar item "{menu_title}" of menu bar 1\n'
            'end tell\n'
            'end tell'
        )
        output = run(["osascript", "-e", script], 12).stdout.strip()
        self.log.append({"action": "menu-accessibility-selection", "label": label, "output": output})
        time.sleep(0.45)

    def click_menu_item(self, menu_title, item_title, label, counter_key=None):
        menus = self.axfind(menu_title)
        menu_bar_item = next((item for item in menus if item.get("AXRole") == "AXMenuBarItem" and item.get("AXTitle") == menu_title and float(item.get("width", 0)) > 2), None)
        if not menu_bar_item:
            raise AssertionError(f"menu bar item not found for {menu_title}: {menus}")
        x = float(menu_bar_item["x"]) + float(menu_bar_item["width"]) / 2
        y = float(menu_bar_item["y"]) + float(menu_bar_item["height"]) / 2
        output = self.helper_cmd("click", x, y)
        self.log.append({"action": "click", "label": label + " menu bar", "x": round(x, 1), "y": round(y, 1), "output": output})
        time.sleep(0.55)
        items = self.axfind(item_title)
        menu_item = next((item for item in items if item.get("AXRole") == "AXMenuItem" and item.get("AXTitle") == item_title and item.get("enabled", True) and float(item.get("width", 0)) > 4 and float(item.get("height", 0)) > 4), None)
        if not menu_item:
            self.key(53, label="escape dismiss unsuccessful menu")
            raise AssertionError(f"menu item {item_title} did not become clickable: {items}")
        self.screenshot(f"probe-menu-{menu_title.lower()}-{item_title.lower().replace(' ', '-').replace('/', '-')}.png", full_screen=True)
        self.log.append({"action": "menu-item-attributes", "label": label, "item": menu_item})
        # Physical press-drag-release and in-menu click tracking are unreliable
        # in GitHub's headless window server even though the menu visibly opens.
        # System Events performs the same accessibility menu command; compare
        # counters/state afterward so a returned object is never treated as proof.
        self.system_events_click_menu_item(menu_title, item_title, label)

    def helper_key(self, keycode, *modifiers, label):
        output = self.helper_cmd("key", str(keycode), *modifiers, self.process.pid)
        self.log.append({"action": "key", "label": label, "output": output, "route": "cg-event"})
        time.sleep(0.45)

    def key(self, keycode, *modifiers, label):
        # System Events owns macOS's accessibility input path and generates the
        # complete physical modifier/key sequence. Use it for plain keys too so
        # every keyboard assertion follows one consistent real-input route.
        names = {"command": "command down", "shift": "shift down", "option": "option down", "control": "control down"}
        unknown = sorted(set(modifiers) - set(names))
        if unknown:
            raise ValueError(f"unknown System Events modifiers: {unknown}")
        using = " using {" + ", ".join(names[m] for m in modifiers) + "}" if modifiers else ""
        pid = self.process.pid if self.process and self.process.poll() is None else 0
        script = (
            'tell application "System Events"\n'
            f'set targetProcess to first process whose unix id is {pid}\n'
            'set frontmost of targetProcess to true\n'
            'delay 0.45\n'
            f'{key_expression(keycode, modifiers)}{using}\n'
            'delay 0.2\n'
            'return name of first process whose frontmost is true\n'
            'end tell'
        )
        result = subprocess.run(["osascript", "-e", script], text=True, capture_output=True, timeout=10)
        output = (result.stdout or result.stderr).strip()
        if result.returncode != 0:
            raise RuntimeError(f"System Events key input failed for {label}: {output}")
        route = "system-events"
        self.log.append({"action": "key", "label": label, "output": output, "route": route})
        time.sleep(0.25)

    def type_text(self, text, label):
        output = self.helper_cmd("type", text, self.process.pid)
        self.log.append({"action": "type", "label": label, "output": output})
        time.sleep(0.3)

    def scroll_rail(self, amount):
        self.geometry()
        rail_x = 100 if self.width >= 1120 else 39
        self.ensure_local_x_visible(rail_x)
        x, y = self.point(rail_x, min(self.height - 80, 700))
        output = self.helper_cmd("scroll", x, y, amount)
        self.log.append({"action": "scroll", "area": "rail", "amount": amount, "output": output})
        time.sleep(0.25)

    def scroll_inspector(self, amount):
        self.geometry()
        inspector_x = self.width - (150 if self.width >= 1240 else 130)
        self.ensure_local_x_visible(inspector_x)
        x, y = self.point(inspector_x, min(self.height - 150, 500))
        output = self.helper_cmd("scroll", x, y, amount)
        self.log.append({"action": "scroll", "area": "inspector", "amount": amount, "output": output})
        time.sleep(0.25)

    def axfind(self, query):
        if not self.process or self.process.poll() is not None:
            return []
        try:
            output = self.helper_cmd("axfind", self.process.pid, query, timeout=20)
            return json.loads(output or "[]")
        except Exception as error:
            self.log.append({"action": "axfind", "query": query, "error": str(error)})
            return []

    def choose_ax_element(self, matches, query=None):
        candidates = [m for m in matches if m.get("width", 0) > 3 and m.get("height", 0) > 3 and m.get("enabled", True)]
        if not candidates:
            return None
        if query:
            exact = [m for m in candidates if any(str(m.get(key, "")).lower() == query.lower() for key in ["AXIdentifier", "AXDescription", "AXTitle", "AXValue"])]
            if exact:
                candidates = exact
        controls = [m for m in candidates if m.get("AXRole") in {"AXButton", "AXRadioButton", "AXPopUpButton", "AXCheckBox", "AXSlider"}]
        candidates = controls or candidates
        return min(candidates, key=lambda m: m.get("width", 9999) * m.get("height", 9999))

    def assert_key_change(self, key, before, action, assertion, timeout=5):
        expected = before.get(key)
        deadline = time.time() + timeout
        while time.time() < deadline:
            action()
            poll_deadline = time.time() + 1.5
            while time.time() < poll_deadline:
                self.fail_if_process_exited(assertion)
                current = self.report(required=True)
                if current.get(key) != expected:
                    self.log.append({"assertion": assertion, "key": key, "before": expected, "after": current.get(key), "passed": True, "windowKey": current.get("windowKey"), "firstResponderType": current.get("firstResponderType")})
                    return current
                time.sleep(0.15)
        current = self.report(required=True)
        self.log.append({"assertion": assertion, "key": key, "before": expected, "after": current.get(key), "passed": False})
        raise AssertionError(f"{assertion}: {key} did not change ({expected!r} -> {current.get(key)!r})")

    def fail_if_process_exited(self, context):
        if self.process and self.process.poll() is not None:
            raise AssertionError(f"application exited during {context} (exit {self.process.returncode})")

    def assert_key_counter(self, counter_key, before, action, assertion, timeout=12):
        expected_count = int(before.get(counter_key, 0) or 0)
        # Keyboard injection on the headless runner is sometimes latent for many
        # seconds rather than dropped. Never guess and re-send a toggle: the two
        # delayed events would cancel each other and manufacture a false failure.
        # One physical keypress gets one long observation window.
        action()
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.fail_if_process_exited(assertion)
            current = self.report(required=True)
            count = int(current.get(counter_key, 0) or 0)
            if count > expected_count:
                self.log.append({"assertion": assertion, "key": counter_key, "before": expected_count, "after": count, "passed": True, "windowKey": current.get("windowKey"), "firstResponderType": current.get("firstResponderType")})
                return current
            time.sleep(0.15)
        current = self.report(required=True)
        count = int(current.get(counter_key, 0) or 0)
        self.log.append({"assertion": assertion, "key": counter_key, "before": expected_count, "after": count, "passed": False})
        raise AssertionError(f"{assertion}: {counter_key} did not increase ({expected_count} -> {count})")

    def click_target(self, query, fallback_x, fallback_y, label, depth=0):
        self.geometry()
        queries = [query]
        if query.startswith("rail."):
            queries.append(query[5:].replace("-", " "))
        queries += {
            "preview.focus": ["Focus preview", "Show editing panels"],
            "playback.toggle": ["Play", "Pause playback"],
            "top.export": ["Export"],
            "timeline.zoom-in": ["Zoom timeline in"],
            "timeline.zoom-out": ["Zoom timeline out"],
        }.get(query, [])
        element = None
        for candidate_query in dict.fromkeys(queries):
            element = self.choose_ax_element(self.axfind(candidate_query), candidate_query)
            if element:
                break
        if element:
            gx = float(element["x"]) + float(element["width"]) / 2
            gy = float(element["y"]) + float(element["height"]) / 2
            local_x = gx - self.content_left
            local_y = gy - self.content_top
            # Accessibility trees can retain offscreen scroll children. Use AX
            # geometry only when the target is actually inside the editor window;
            # otherwise the deterministic coordinate fallback remains honest.
            if 0 <= local_x < self.width and 0 <= local_y < self.height:
                if depth == 0 and self.ensure_local_x_visible(local_x):
                    return self.click_target(query, fallback_x, fallback_y, label, depth=1)
                output = self.helper_cmd("click", gx, gy)
                self.log.append({"action": "click", "label": label, "query": query, "x": round(gx, 1), "y": round(gy, 1), "accessibility": element, "output": output})
                time.sleep(0.45)
                return
        self.click(fallback_x, fallback_y, label)

    def click_ax_control_global(self, query, label):
        element = self.choose_visible_control(query)
        if not element:
            raise AssertionError(f"accessibility target for {label} was not found: {query}")
        gx = float(element["x"]) + float(element["width"]) / 2
        gy = float(element["y"]) + float(element["height"]) / 2
        output = self.helper_cmd("click", gx, gy)
        self.log.append({"action": "click", "label": label, "query": query, "x": round(gx, 1), "y": round(gy, 1), "accessibility": element, "output": output})
        time.sleep(0.45)

    def click_export_format_picker(self, label):
        self.geometry()
        element = self.choose_visible_control("top.format")
        if not element:
            current = str(self.report(required=True).get("exportFormat", "mp4"))
            display_value = "PRORES" if current == "proRes" else current.upper()
            matches = self.axfind(display_value)
            candidates = []
            for match in matches:
                if match.get("AXRole") != "AXPopUpButton" or not match.get("enabled", True):
                    continue
                center_y = float(match.get("y", 0)) + float(match.get("height", 0)) / 2
                # The export inspector contains the same value in a second popup.
                # Only the top toolbar control lives in this narrow global-Y band;
                # offscreen scroll children can otherwise sort before it.
                if self.content_top <= center_y <= self.content_top + 100:
                    candidates.append(match)
            element = sorted(candidates, key=lambda item: float(item.get("x", 0)))[0] if candidates else None
        if not element:
            raise AssertionError(f"accessibility target for {label} was not found: top.format")
        gx = float(element["x"]) + float(element["width"]) / 2
        gy = float(element["y"]) + float(element["height"]) / 2
        output = self.helper_cmd("click", gx, gy)
        self.log.append({"action": "click", "label": label, "query": "top.format", "x": round(gx, 1), "y": round(gy, 1), "accessibility": element, "output": output})
        time.sleep(0.45)

    def choose_export_format(self, target, display_value, arrow_keycode, steps, label):
        self.click_export_format_picker(label + " open")
        for _ in range(steps):
            self.helper_key(arrow_keycode, label=label + " menu navigation")
        self.helper_key(36, label=label + " accept")
        time.sleep(0.5)
        if str(self.report(required=True).get("exportFormat", "")) == target:
            return
        # If the headless window server routed the arrows around the open popup,
        # the menu is still visible and exposes the same target as a real item.
        # Click that item physically rather than falling back to AXPress.
        matches = self.axfind(display_value)
        items = [m for m in matches if m.get("AXRole") == "AXMenuItem" and m.get("width", 0) > 3 and m.get("height", 0) > 3 and m.get("enabled", True)]
        if items:
            item = sorted(items, key=lambda m: (float(m.get("y", 0)), float(m.get("x", 0))))[0]
            gx = float(item["x"]) + float(item["width"]) / 2
            gy = float(item["y"]) + float(item["height"]) / 2
            output = self.helper_cmd("click", gx, gy)
            self.log.append({"action": "click", "label": label + " menu item", "x": round(gx, 1), "y": round(gy, 1), "accessibility": item, "output": output})
            time.sleep(0.45)

    def choose_visible_control(self, query, occurrence=0):
        matches = self.axfind(query)
        candidates = [m for m in matches if m.get("width", 0) > 3 and m.get("height", 0) > 3 and m.get("enabled", True)]
        if not candidates:
            return None
        exact = [m for m in candidates if any(str(m.get(key, "")).lower() == query.lower() for key in ["AXIdentifier", "AXDescription", "AXTitle", "AXValue"])]
        candidates = exact or candidates
        controls = [m for m in candidates if m.get("AXRole") in {"AXButton", "AXRadioButton", "AXPopUpButton", "AXCheckBox", "AXSlider", "AXTextField"}]
        candidates = controls or candidates
        candidates = sorted(candidates, key=lambda m: (float(m.get("y", 0)), float(m.get("x", 0))))
        return candidates[min(occurrence, len(candidates) - 1)]

    def scroll_ax_into_view(self, query, label, occurrence=0):
        # Inspector scroll children exist in the accessibility tree while they
        # are far outside the visible scroll viewport. Scroll in small physical
        # wheel units, re-querying after each one; this converges even though
        # macOS line-unit scrolling is nonlinear and headless input is latent.
        for _ in range(60):
            self.geometry()
            element = self.choose_visible_control(query, occurrence=occurrence)
            if not element:
                raise AssertionError(f"accessibility target for {label} was not found: {query}")
            center_y = float(element["y"]) + float(element["height"]) / 2
            viewport_top = self.content_top + 180
            viewport_bottom = self.content_top + self.height - 180
            if viewport_top <= center_y <= viewport_bottom:
                self.log.append({"action": "scroll-target-visible", "label": label, "query": query, "y": round(center_y, 1)})
                return element
            distance = center_y - (viewport_top + viewport_bottom) / 2
            lines = max(2, min(10, int(abs(distance) / 55) + 1))
            self.scroll_inspector(-lines if distance > 0 else lines)
        raise AssertionError(f"inspector target for {label} did not scroll into view: {query}")

    def capture_inspector_section(self, query, label, name):
        self.scroll_ax_into_view(query, label)
        self.screenshot(name)

    def write_accessibility_diagnostics(self):
        if not self.process or self.process.poll() is not None:
            return
        try:
            direct_trust = self.helper_cmd("axtrusted")
            try:
                direct_trust += " post-access:" + self.helper_cmd("postaccess")
            except Exception as error:
                direct_trust += " post-access-error:" + str(error)
            quoted = str(self.helper).replace("'", "'\''")
            wrapped = subprocess.run(["osascript", "-e", f'do shell script "\'{quoted}\' axtrusted"'], text=True, capture_output=True, timeout=10)
            (self.work / "accessibility-trusted.txt").write_text("direct: " + direct_trust + "\nvia-osascript: " + wrapped.stdout.strip() + "\nstderr: " + wrapped.stderr)
            tree = self.helper_cmd("axdump", self.process.pid, timeout=30)
            (self.work / "accessibility-tree.json").write_text(tree)
            script = 'tell application "System Events" to tell process "OpenStudioNative" to get name of UI elements of window 1'
            result = subprocess.run(["osascript", "-e", script], text=True, capture_output=True, timeout=10)
            (self.work / "applescript-accessibility.txt").write_text("stdout:\n" + result.stdout + "\nstderr:\n" + result.stderr)
        except Exception as error:
            (self.work / "accessibility-error.txt").write_text(str(error))

    def wait_for_editable(self, timeout=45):
        deadline = time.time() + timeout
        last = {}
        while time.time() < deadline:
            last = self.report(required=True)
            if last.get("canEdit") and last.get("duration", 0) > 0:
                return last
            if last.get("lastError"):
                raise AssertionError(f"project composition failed while opening: {last['lastError']}")
            time.sleep(0.35)
        raise AssertionError(f"fixture project did not become editable within {timeout}s: {last}")

    def screenshot(self, name, full_screen=False):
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
        # Also ask macOS for the real window/display capture. AVPlayer-backed
        # video layers are not guaranteed to participate in AppKit cacheDisplay,
        # so keeping both images separates app rendering bugs from capture-method
        # artifacts instead of silently trusting a black preview.
        external = output.with_name(output.stem + "-external" + output.suffix)
        window_id = int(self.window.get("id", 0))
        if not full_screen:
            run(["/usr/sbin/screencapture", "-x", f"-l{window_id}", str(external)], 20, check=False)
        if full_screen or not external.exists() or external.stat().st_size < 5_000:
            run(["/usr/sbin/screencapture", "-x", str(external)], 20, check=False)
        if output.exists() and output.stat().st_size > 5_000:
            return output
        if external.exists() and external.stat().st_size > 5_000:
            shutil.copy2(external, output)
            return output
        raise RuntimeError(f"screencapture failed for {name}")

    def targeted_mouse_diagnostic(self, query, label):
        # Diagnostic only: post the same real CG mouse sequence directly to the
        # editor process after a HID-routed click failed. If this targeted event
        # toggles the control, the app hit test was capable of handling the click
        # and the failure belongs to WindowServer/HID routing; if it does not,
        # the control/layout itself remains suspect. The probe still fails.
        element = self.choose_visible_control(query)
        if not element:
            self.log.append({"action": "targeted-mouse-diagnostic", "label": label, "query": query, "error": "target not found"})
            return
        gx = float(element["x"]) + float(element["width"]) / 2
        gy = float(element["y"]) + float(element["height"]) / 2
        output = self.helper_cmd("click", gx, gy, self.process.pid)
        time.sleep(2.0)
        state = self.report(required=True)
        self.log.append({
            "action": "targeted-mouse-diagnostic",
            "label": label,
            "query": query,
            "x": round(gx, 1),
            "y": round(gy, 1),
            "output": output,
            "playbackToggleCount": state.get("playbackToggleCount"),
            "isPlaying": state.get("isPlaying"),
            "lastMouseHitTest": state.get("lastMouseHitTest"),
            "lastMouseUpHitTest": state.get("lastMouseUpHitTest"),
        })

    def assert_change(self, key, before, action, label, timeout=8, ax_query=None):
        action()
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.fail_if_process_exited(label)
            after = self.report()
            if after.get(key) != before.get(key):
                self.log.append({"assertion": label, "key": key, "before": before.get(key), "after": after.get(key), "passed": True, "windowKey": after.get("windowKey"), "firstResponderType": after.get("firstResponderType")})
                return after
            time.sleep(0.2)
        if ax_query and self.process and self.process.poll() is None:
            # A click that reactivates a window after a modal panel can be
            # consumed by macOS before it reaches the control. Retry the real
            # mouse gesture once before using the separate Accessibility trust
            # path; the retry is visible in the probe log rather than hidden.
            action()
            self.log.append({"action": "event-retry", "label": label})
            retry_deadline = time.time() + min(timeout, 2.0)
            while time.time() < retry_deadline:
                after = self.report()
                if after.get(key) != before.get(key):
                    self.log.append({"assertion": label, "key": key, "before": before.get(key), "after": after.get(key), "passed": True, "eventRetry": True})
                    return after
                time.sleep(0.15)
            # Event posting and Accessibility control are separate macOS trust
            # paths. If the synthetic mouse is swallowed on a hardened runner,
            # still exercise the real button action through its AX control; drag
            # operations below remain strict CGEvent coverage and will fail loudly.
            output = self.helper_cmd("axpress", self.process.pid, ax_query, timeout=15)
            self.log.append({"action": "axpress", "label": label, "query": ax_query, "output": output})
            deadline = time.time() + timeout
            while time.time() < deadline:
                after = self.report()
                if after.get(key) != before.get(key):
                    self.log.append({"assertion": label, "key": key, "before": before.get(key), "after": after.get(key), "passed": True, "accessibilityFallback": True})
                    return after
                time.sleep(0.2)
        after = self.report()
        self.log.append({"assertion": label, "key": key, "before": before.get(key), "after": after.get(key), "passed": False})
        raise AssertionError(f"{label}: {key} did not change ({before.get(key)} -> {after.get(key)})")

    def click_and_assert_count(self, key, x, y, label):
        before = self.report(required=True)
        query = {
            "rail split": "rail.split",
            "rail heal": "rail.heal",
            "rail add zoom": "rail.zoom",
            "rail camera": "rail.camera",
            "rail mask": "rail.mask",
            "rail cursor": "rail.cursor",
            "rail caption": "rail.caption",
            "rail shortcut keys": "rail.keys",
            "rail title": "rail.title",
            "rail callout": "rail.callout",
            "rail arrow": "rail.arrow",
            "rail spotlight": "rail.spotlight",
        }.get(label, "")
        if query:
            action = lambda: self.click_target(query, x, y, label)
        else:
            action = lambda: self.click(x, y, label)
        return self.assert_change(key, before, action, label, ax_query=query or None)


    def seek_with_playback_slider(self, seconds):
        for attempt in range(3):
            self.geometry()
            matches = self.axfind("playback.position")
            element = self.choose_ax_element(matches, "playback.position")
            if not element:
                # Fallback to the timeline ruler, which also scrubs on mouse drag.
                x = self.timeline_x(seconds)
                _, _, clip_y, _ = self.timeline_geometry()
                self.drag(self.timeline_x(float(self.report(required=True).get("currentTime", 0))), clip_y - 28, x, clip_y - 28, "timeline ruler seek")
            else:
                duration = max(0.01, float(self.report(required=True).get("duration", 1)))
                current = max(0, min(1, float(self.report(required=True).get("currentTime", 0)) / duration))
                target = max(0, min(1, seconds / duration))
                x = float(element["x"])
                y = float(element["y"]) + float(element["height"]) / 2
                width = float(element["width"])
                # Keep the synthetic drag inside the knob's hit area at the endpoints;
                # macOS sliders do not necessarily capture a mouse-down exactly on the
                # final fractional track pixel.
                output = self.helper_cmd("drag", x + 5 + (width - 10) * current, y, x + 5 + (width - 10) * target, y, timeout=15)
                self.log.append({"action": "drag", "label": "playback slider seek", "target": seconds, "attempt": attempt + 1, "output": output})
                time.sleep(0.55)
            deadline = time.time() + 4
            while time.time() < deadline:
                current_time = float(self.report(required=True).get("currentTime", -1))
                if abs(current_time - seconds) < 0.45:
                    return
                time.sleep(0.2)
        raise AssertionError(f"playback slider seek did not reach {seconds}: {self.report(required=True)}")


    def probe_recording_roundtrip(self):
        # Exercise the real ScreenCaptureKit path through the same toolbar a
        # user clicks. The fixture disables countdown so this remains a bounded
        # CI test; pause/resume and marker capture are part of the round trip.
        capture_inputs = self.report(required=True)
        # CGPreflightScreenCaptureAccess in the helper measures the unsigned
        # helper binary, not the app under test. ScreenCaptureKit display/window
        # enumeration in the app is the meaningful permission signal here.
        if int(capture_inputs.get("availableDisplayCount", 0)) < 1 and int(capture_inputs.get("availableWindowCount", 0)) < 1:
            self.log.append({"action": "recording-roundtrip", "skipped": "the app could not enumerate any ScreenCaptureKit inputs in this runner"})
            return
        # Export completion reveals the output in Finder. Bring the editor back
        # to the front explicitly so the first toolbar click is a real control
        # press rather than merely window activation.
        self.helper_cmd("activate", self.process.pid)
        time.sleep(0.5)
        self.click_target("top.record", self.width - 130, 61, "toolbar record")
        deadline = time.time() + 20
        while time.time() < deadline:
            current = self.report(required=True)
            if current.get("isRecording"):
                break
            if current.get("lastError"):
                raise AssertionError(f"toolbar recording failed to start: {current['lastError']}")
            time.sleep(0.3)
        else:
            raise AssertionError(f"toolbar recording did not start: {current}")

        time.sleep(1.2)
        recording = self.report(required=True)
        self.assert_change("isRecordingPaused", recording, lambda: self.click_target("top.recording-pause", self.width - 270, 61, "recording pause"), "recording-pause click", ax_query="top.recording-pause")
        paused = self.report(required=True)
        self.assert_change("isRecordingPaused", paused, lambda: self.click_target("top.recording-pause", self.width - 270, 61, "recording resume"), "recording-resume click", ax_query="top.recording-pause")
        resumed = self.report(required=True)
        self.assert_change("isRecordingPaused", resumed, lambda: self.key(49, "option", label="option-space recording pause"), "recording-pause hotkey")
        hotkey_paused = self.report(required=True)
        self.assert_change("isRecordingPaused", hotkey_paused, lambda: self.key(49, "option", label="option-space recording resume"), "recording-resume hotkey")
        # The floating capture HUD is a separate nonactivating panel outside the
        # editor window, so the normal window-clipped targeting helper cannot
        # reach it. Toggle a real drawing tool on/off through physical clicks;
        # this proves the panel accepts input while leaving no overlay active to
        # intercept the remaining stop/marker controls.
        drawing_off = self.report(required=True)
        self.assert_change("recordingDrawingTool", drawing_off, lambda: self.click_ax_control_global("Pen", "recording pen tool enable"), "recording-pen-tool enable")
        drawing_on = self.report(required=True)
        self.assert_change("recordingDrawingTool", drawing_on, lambda: self.click_ax_control_global("Pen", "recording pen tool disable"), "recording-pen-tool disable")
        # Capture the live floating control surface while recording is active;
        # post-stop editor screenshots cannot prove that its compact monochrome
        # icons/controls render correctly.
        self.screenshot("probe-recording-active.png", full_screen=True)
        # Live recorder events are private until capture finalization, so the
        # click and hotkey are both injected now and the final imported count
        # below proves that each path contributed one marker.
        self.click_target("top.recording-marker", self.width - 205, 61, "recording marker")
        time.sleep(0.25)
        self.key(46, "command", "shift", label="command-shift-m recording marker")
        time.sleep(0.25)
        self.key(47, "command", "shift", label="command-shift-period stop recording")
        deadline = time.time() + 35
        while time.time() < deadline:
            current = self.report(required=True)
            # `mediaPath` is switched before the asynchronous asset/duration and
            # interaction-sidecar import completes. Wait until the Loading state
            # clears; otherwise the probe can compare markers against the stale
            # pre-recording project that still occupies the editor for a moment.
            if not current.get("isRecording") and "Capture " in str(current.get("mediaPath", "")) and not str(current.get("statusMessage", "")).startswith("Loading ") and current.get("canEdit") and float(current.get("duration", 0)) > 0.2:
                break
            if current.get("lastError"):
                raise AssertionError(f"recorded media failed to open: {current['lastError']}")
            time.sleep(0.4)
        else:
            raise AssertionError(f"recorded media did not open in the editor: {current}")
        if int(current.get("recordingMarkerCount", 0)) < 2:
            raise AssertionError(f"recording marker click/hotkey were not both captured into interaction events: {current}")
        capture_source = Path(str(current.get("mediaPath", "")))
        if not capture_source.exists() or capture_source.stat().st_size < 20_000:
            raise AssertionError(f"recorded capture is missing or implausibly small: {capture_source}")
        # Keep the real finalized capture in the artifact bundle. The editor
        # opening it proves AV validity, while the artifact lets release QA
        # inspect exactly what ScreenCaptureKit wrote instead of inferring that
        # from a preview screenshot alone.
        shutil.copy2(capture_source, self.work / ("recorded-capture" + capture_source.suffix))
        self.screenshot("probe-recording-roundtrip.png")

    def hit_windows_at_local(self, x, y, label):
        self.geometry()
        gx, gy = self.point(x, y)
        try:
            hits = json.loads(self.helper_cmd("hitwindows", gx, gy) or "[]")
        except Exception as error:
            hits = [{"error": str(error)}]
        self.log.append({"action": "hit-windows", "label": label, "x": round(gx, 1), "y": round(gy, 1), "hits": hits})
        return gx, gy, hits

    def probe_speaker_notes_focus(self):
        # Inspector segmented controls are real controls too: switch recording
        # window/area/display modes and require the model value to follow each
        # click. Window mode remains safe because no recording starts.
        inspector_left = self.width - (304 if self.width >= 1240 else 264)
        mode_y = 163
        self.assert_change("recordingMode", self.report(required=True), lambda: self.click_target("recording.mode.window", inspector_left + 158, mode_y, "inspector window mode"), "inspector-window-mode click", ax_query="recording.mode.window")
        self.assert_change("recordingMode", self.report(required=True), lambda: self.click_target("recording.mode.area", inspector_left + 229, mode_y, "inspector area mode"), "inspector-area-mode click", ax_query="recording.mode.area")
        self.assert_change("recordingMode", self.report(required=True), lambda: self.click_target("recording.mode.display", inspector_left + 74, mode_y, "inspector display mode"), "inspector-display-mode click", ax_query="recording.mode.display")

        # Native checkbox chrome is replaced by the monochrome Amulet control;
        # toggle it in both directions so custom drawing is also proven clickable.
        notes_checkbox = self.report(required=True)
        self.assert_change("speakerNotesShown", notes_checkbox, lambda: self.click_target("Speaker notes visible", inspector_left + 34, 617, "speaker-notes visibility checkbox"), "speaker-notes-checkbox off", ax_query="Speaker notes visible")
        notes_checkbox_off = self.report(required=True)
        self.assert_change("speakerNotesShown", notes_checkbox_off, lambda: self.click_target("Speaker notes visible", inspector_left + 34, 617, "speaker-notes visibility checkbox on"), "speaker-notes-checkbox on", ax_query="Speaker notes visible")

        # Editable inspector text must receive real key input. Besides proving
        # the control itself, the trailing space verifies that editor-wide
        # playback hotkeys remain disabled while a text field has focus.
        field_focused = False
        for attempt in range(2):
            self.click_target("inspector.speaker-notes", inspector_left + 140, 300, "speaker notes field" if attempt == 0 else "speaker notes field retry")
            focus_deadline = time.time() + 1.5
            while time.time() < focus_deadline:
                focus_report = self.report(required=True)
                if "Text" in str(focus_report.get("firstResponderType", "")):
                    field_focused = True
                    break
                time.sleep(0.15)
            if field_focused:
                break
            if attempt == 0:
                self.log.append({"action": "event-retry", "label": "speaker notes field focus"})
        if not field_focused:
            raise AssertionError(f"speaker notes click did not focus a text responder after a physical retry: {self.report(required=True).get('firstResponderType')}")
        self.type_text("Demo notes", "speaker notes unicode input")
        deadline = time.time() + 3
        while time.time() < deadline:
            notes_report = self.report(required=True)
            if "Demo notes" in str(notes_report.get("speakerNotes", "")):
                break
            time.sleep(0.2)
        else:
            raise AssertionError(f"speaker notes field did not receive typed text: {notes_report}")
        if "Text" not in str(notes_report.get("firstResponderType", "")):
            raise AssertionError(f"speaker notes click did not focus a text responder: {notes_report.get('firstResponderType')}")
        notes_before_space = str(notes_report.get("speakerNotes", ""))
        self.helper_key(49, label="space inside focused speaker notes")
        deadline = time.time() + 2
        while time.time() < deadline:
            notes_after_space = self.report(required=True)
            if len(str(notes_after_space.get("speakerNotes", ""))) > len(notes_before_space) and not notes_after_space.get("isPlaying"):
                break
            time.sleep(0.15)
        else:
            raise AssertionError(f"space did not edit focused speaker notes or triggered playback: {notes_after_space}")
        # Keyboard text injection is intentionally targeted at the editor PID so
        # it can measure text input independently of frontmost-process timing.
        # Before testing the focus-escape click, restore the real precondition a
        # user is in while editing: the editor itself is active and key. Keep
        # the raw window list in diagnostics so a hidden field-editor/panel
        # window is visible if activation ever fails on a headless runner.
        pre_activation = self.report(required=True)
        self.log.append({"action": "speaker-focus-pre-activation", "windowKey": pre_activation.get("windowKey"), "applicationActive": pre_activation.get("applicationActive"), "firstResponderType": pre_activation.get("firstResponderType"), "windows": self.raw_windows()})
        self.helper_cmd("activate", self.process.pid)
        activation_deadline = time.time() + 4
        while time.time() < activation_deadline:
            activated = self.report(required=True)
            if activated.get("windowKey") and activated.get("applicationActive"):
                break
            self.helper_cmd("activate", self.process.pid)
            time.sleep(0.3)
        else:
            self.log.append({"action": "speaker-focus-activation-failed", "windows": self.raw_windows()})
            raise AssertionError(f"editor window did not become key/active before the focus-escape click: {activated}")
        self.log.append({"action": "speaker-focus-activated", "windowKey": activated.get("windowKey"), "applicationActive": activated.get("applicationActive"), "firstResponderType": activated.get("firstResponderType"), "windows": self.raw_windows()})
        focus_escape_report = None
        focus_escape_retry = False
        canvas_x = self.central_x()
        canvas_y = 150
        gx = gy = 0
        candidates = [
            (canvas_x, canvas_y),
            (max(260, canvas_x - 300), canvas_y),
            (canvas_x, canvas_y + 150),
            (max(260, canvas_x - 300), canvas_y + 150),
        ]
        for candidate_index, (candidate_x, candidate_y) in enumerate(candidates):
            gx, gy, hits = self.hit_windows_at_local(candidate_x, candidate_y, "speaker focus escape target scan")
            blocking = [hit for hit in hits if hit.get("owner") == "UserNotificationCenter"]
            if not blocking:
                canvas_x, canvas_y = candidate_x, candidate_y
                self.log.append({"action": "speaker-focus-target-selected", "x": round(gx, 1), "y": round(gy, 1), "candidateIndex": candidate_index})
                break
        else:
            self.log.append({"action": "speaker-focus-target-blocked", "candidates": len(candidates)})
        for attempt in range(3):
            gx, gy, _ = self.hit_windows_at_local(canvas_x, canvas_y, "speaker focus escape target" if attempt == 0 else f"speaker focus escape target retry {attempt + 1}")
            self.click(canvas_x, canvas_y, "leave speaker notes focus" if attempt == 0 else f"leave speaker notes focus retry {attempt + 1}")
            deadline = time.time() + 3
            while time.time() < deadline:
                unfocused_report = self.report(required=True)
                if "Text" not in str(unfocused_report.get("firstResponderType", "")):
                    focus_escape_report = unfocused_report
                    break
                time.sleep(0.15)
            if focus_escape_report:
                break
            if attempt < 2:
                focus_escape_retry = True
                self.log.append({"action": "event-retry", "label": "leave speaker notes focus"})
        if not focus_escape_report:
            targeted_output = self.helper_cmd("click", gx, gy, self.process.pid)
            time.sleep(1.2)
            targeted_state = self.report(required=True)
            self.log.append({"action": "targeted-mouse-diagnostic", "label": "speaker notes focus escape", "x": round(gx, 1), "y": round(gy, 1), "output": targeted_output, "firstResponderType": targeted_state.get("firstResponderType"), "windowKey": targeted_state.get("windowKey"), "lastMouseHitTest": targeted_state.get("lastMouseHitTest")})
            raise AssertionError(f"clicking the preview canvas did not resign speaker-notes text focus after physical retries: {unfocused_report.get('firstResponderType')}")
        self.log.append({"assertion": "speaker-notes focus escape click", "passed": True, "eventRetry": focus_escape_retry, "firstResponderType": focus_escape_report.get("firstResponderType"), "windowKey": focus_escape_report.get("windowKey")})


    def probe_editor(self):
        report = self.report(required=True)
        self.geometry()
        report = self.wait_for_editable()
        self.write_accessibility_diagnostics()
        self.screenshot("probe-main.png")
        verify_external_video_pixels(str(self.work / "probe-main-external.png"))

        # The first synthetic mouse-down may only activate a backgrounded Mac
        # window. Wait for real key/application state first, then spend an inert
        # canvas click so transport/layer clicks measure behavior rather than
        # window activation semantics. This ordering is important on CI because
        # AppleScript activation occasionally completes after the first click.
        deadline = time.time() + 5
        while time.time() < deadline:
            activation_state = self.report(required=True)
            if activation_state.get("windowKey") and activation_state.get("applicationActive"):
                break
            self.helper_cmd("activate", self.process.pid)
            time.sleep(0.3)
        else:
            raise AssertionError(f"editor window did not become key/active: {activation_state}")
        self.log.append({"action": "activation-state", "windowKey": activation_state.get("windowKey"), "applicationActive": activation_state.get("applicationActive"), "firstResponderType": activation_state.get("firstResponderType")})
        self.click(self.central_x(), 150, "activate editor window")
        self.helper_cmd("activate", self.process.pid)
        time.sleep(0.8)

        # Cmd+I has no editor-local fallback, so opening and dismissing the
        # import panel is a pure native menu key-equivalent probe. It separates
        # menu delivery problems from individual shortcut definitions without
        # changing the project.
        windows_before_import = self.raw_window_count()
        self.key(34, "command", label="command-i import panel")
        deadline = time.time() + 4
        import_panel_opened = False
        while time.time() < deadline:
            if windows_before_import >= 0 and self.raw_window_count() > windows_before_import:
                import_panel_opened = True
                break
            time.sleep(0.2)
        self.log.append({"action": "menu-key-equivalent-probe", "shortcut": "command-i", "opened": import_panel_opened, "windowsBefore": windows_before_import, "windowsAfter": self.raw_window_count()})
        if import_panel_opened:
            self.key(53, label="escape dismiss import panel")
            deadline = time.time() + 3
            while time.time() < deadline:
                if self.raw_window_count() <= windows_before_import:
                    break
                time.sleep(0.2)

        # Shifted-letter menu matching is diagnosed independently with Save As:
        # unlike Focus Preview it lives in the standard File menu and simply
        # opens a panel that can be dismissed without changing the fixture.
        windows_before_save_as = self.raw_window_count()
        self.key(1, "command", "shift", label="command-shift-s save-as panel")
        deadline = time.time() + 4
        save_as_panel_opened = False
        while time.time() < deadline:
            if windows_before_save_as >= 0 and self.raw_window_count() > windows_before_save_as:
                save_as_panel_opened = True
                break
            time.sleep(0.2)
        self.log.append({"action": "menu-key-equivalent-probe", "shortcut": "command-shift-s", "opened": save_as_panel_opened, "windowsBefore": windows_before_save_as, "windowsAfter": self.raw_window_count(), "lastKeyEvent": self.report(required=True).get("lastKeyEvent", "")})
        if save_as_panel_opened:
            self.key(53, label="escape dismiss save-as panel")
            deadline = time.time() + 3
            while time.time() < deadline:
                if self.raw_window_count() <= windows_before_save_as:
                    break
                time.sleep(0.2)

        # Before the player-overlay transport, prove whether an ordinary
        # non-overlapping toolbar button can receive the same physical mouse
        # stream. Preview Focus is icon-only, so this is both an accessibility
        # and layout-state test; when overlay input fails, its result separates
        # a product hit-test bug from a runner-wide mouse routing failure.
        before = self.report(required=True)
        focus_x = self.width - 235
        self.assert_change("previewFocusMode", before, lambda: self.click_target("preview.focus", focus_x, 61, "focus preview"), "focus-preview click", ax_query="preview.focus")
        self.screenshot("probe-focus.png")
        focused = self.report(required=True)
        self.assert_change("previewFocusMode", focused, lambda: self.click_target("preview.focus", focus_x, 61, "leave focus preview"), "leave-focus-preview click", ax_query="preview.focus")

        # Playback transport: click the real custom play control and verify the
        # player state, then pause again. This also catches duplicate native
        # transport chrome because that overlay would steal the click.
        # Measure the transport action counter rather than only the transient
        # isPlaying flag: on heavily loaded headless runners event delivery and
        # probe polling can be delayed long enough for the ten-second fixture to
        # reach its natural end (which correctly resets isPlaying) even though
        # the real mouse click did fire.
        try:
            self.assert_change("playbackToggleCount", report, lambda: self.click_target("playback.toggle", self.playback_button_x(), self.height - 232, "play"), "play click", timeout=12)
        except AssertionError:
            self.targeted_mouse_diagnostic("playback.toggle", "play click")
            raise
        playback_deadline = time.time() + 4
        playback_state = self.report(required=True)
        while time.time() < playback_deadline:
            playback_state = self.report(required=True)
            if playback_state.get("isPlaying") or float(playback_state.get("currentTime", 0)) > 0.01:
                break
            time.sleep(0.15)
        if not playback_state.get("isPlaying") and float(playback_state.get("currentTime", 0)) <= 0.01:
            raise AssertionError(f"play click toggled the transport but playback time never advanced: {playback_state}")
        # If delayed input meant the short fixture already finished, restart it
        # through the keyboard path; the physical pause click below is then still
        # measured against a live player instead of racing natural end-of-media.
        if not playback_state.get("isPlaying") and float(playback_state.get("playerRate", 0) or 0) <= 0.01 and float(playback_state.get("currentTime", 0)) >= float(playback_state.get("duration", 0)) - 0.25:
            restarted = self.assert_key_counter("playbackToggleCount", playback_state, lambda: self.key(49, label="restart playback after delayed play click"), "restart-after-play-click", timeout=8)
            if not restarted.get("isPlaying"):
                raise AssertionError(f"restart after end-of-media incremented the transport but did not resume playback: {restarted}")
        playing = self.report(required=True)
        self.assert_change("playbackToggleCount", playing, lambda: self.click(self.playback_button_x(), self.height - 232, "pause"), "pause click", timeout=12)
        pause_deadline = time.time() + 3
        paused = self.report(required=True)
        while time.time() < pause_deadline:
            paused = self.report(required=True)
            if not paused.get("isPlaying"):
                break
            time.sleep(0.15)
        if paused.get("isPlaying"):
            raise AssertionError(f"pause click incremented the transport without pausing playback: {paused}")
        # Delayed synthetic input can let the first transport click carry the
        # ten-second fixture close to its end. Reset through the transport slider;
        # the clip-body gesture itself is asserted later in timeline manipulation.
        self.seek_with_playback_slider(0.5)
        paused = self.report(required=True)
        space_playing = self.assert_key_counter("playbackToggleCount", paused, lambda: self.key(49, label="space play"), "space-play hotkey", timeout=10)
        if space_playing.get("isPlaying") == paused.get("isPlaying"):
            raise AssertionError(f"space play incremented the transport action but did not invert playback: {paused.get('isPlaying')} -> {space_playing}")
        space_paused = self.assert_key_counter("playbackToggleCount", space_playing, lambda: self.key(49, label="space pause"), "space-pause hotkey", timeout=10)
        if space_paused.get("isPlaying") != paused.get("isPlaying"):
            raise AssertionError(f"second space press did not restore the pre-hotkey playback state: {paused.get('isPlaying')} -> {space_paused}")
        if self.report(required=True).get("currentTime", 0) <= 0.01:
            raise AssertionError("playback time did not advance after play click")

        def press_arrow_until(keycode, modifiers, label, predicate):
            # Input-injection paths have different failure modes on headless
            # runners: CGEvent is hardware-like but can be dropped for keyboard
            # input, while System Events is usually reliable but can miss one
            # synthetic arrow. Retry only while the observed playhead has not
            # changed, so a successfully delivered key is never sent twice.
            routes = [
                lambda: self.key(keycode, *modifiers, label=label),
                lambda: self.helper_key(keycode, *modifiers, label=label + " targeted retry"),
                lambda: self.key(keycode, *modifiers, label=label + " final retry"),
            ]
            for send in routes:
                send()
                deadline = time.time() + 4.0
                while time.time() < deadline:
                    value = float(self.report(required=True).get("currentTime", 0))
                    if predicate(value):
                        return value
                    time.sleep(0.15)
            raise AssertionError(f"{label} did not move the playhead after direct and System Events input")

        # ⇧⌘G is intentionally unbound: it proves that System Events can deliver
        # a shifted letter keyDown to the application independently of menu
        # key-equivalent matching before the bound ⇧⌘F assertion below.
        self.key(5, "command", "shift", label="diagnostic unbound command-shift-g")
        diagnostic_key = self.report(required=True).get("lastKeyEvent", "")
        self.log.append({"action": "diagnostic-key-observation", "lastKeyEvent": diagnostic_key})
        playback_menu_closed = self.report(required=True)
        self.assert_change("playbackToggleCount", playback_menu_closed, lambda: self.click_menu_item("Timeline", "Play/Pause", "timeline menu play pause", counter_key="playbackToggleCount"), "timeline-menu-play-pause click")
        playback_menu_toggled = self.report(required=True)
        self.assert_change("playbackToggleCount", playback_menu_toggled, lambda: self.click_menu_item("Timeline", "Play/Pause", "timeline menu play pause again", counter_key="playbackToggleCount"), "timeline-menu-play-pause second click")
        magnification_menu_closed = self.report(required=True)
        self.assert_change("timelineMagnification", magnification_menu_closed, lambda: self.click_menu_item("Timeline", "Zoom Timeline In", "timeline menu zoom in"), "timeline-menu-zoom-in click", timeout=8)
        magnification_menu_opened = self.report(required=True)
        self.assert_change("timelineMagnification", magnification_menu_opened, lambda: self.click_menu_item("Timeline", "Zoom Timeline Out", "timeline menu zoom out"), "timeline-menu-zoom-out click", timeout=8)
        # The two transport menu actions may let the short fixture reach its
        # natural end on a loaded runner. Re-seek through the transport slider so
        # subsequent arrow-key assertions measure movement rather than end state.
        self.seek_with_playback_slider(0.5)
        menu_closed = self.report(required=True)
        self.assert_change("previewFocusMode", menu_closed, lambda: self.click_menu_item("Preview", "Preview Focus", "preview menu focus preview", counter_key="previewFocusToggleCount"), "preview-menu-focus-preview click", timeout=8)
        if self.process and self.process.poll() is not None:
            raise AssertionError(f"application exited immediately after the Preview Focus menu command (exit {self.process.returncode})")
        # The menu item is a single checked toggle, so one real activation proves
        # the menu path. Exercising inverse state through the hotkey avoids a
        # second headless menu-tracking pass that can outlive its own mouse-up.
        self.key(53, label="escape after preview menu probe")
        # Hotkeys are toggle commands, so verify inversion relative to the
        # state left by the preceding menu probe instead of assuming a direction.
        # That keeps the assertion meaningful without sending corrective clicks
        # that can double-toggle during headless input/report latency.
        unfocused = self.report(required=True)
        focus_hotkeyed = self.assert_key_counter("previewFocusToggleCount", unfocused, lambda: self.key(3, "command", "option", label="command-option-f focus preview"), "focus-preview hotkey")
        if focus_hotkeyed.get("previewFocusMode") == unfocused.get("previewFocusMode"):
            raise AssertionError(f"focus hotkey incremented the action but did not invert focus mode: {unfocused.get('previewFocusMode')} -> {focus_hotkeyed}")
        hotkey_focused = self.report(required=True)
        leave_hotkeyed = self.assert_key_counter("previewFocusToggleCount", hotkey_focused, lambda: self.key(3, "command", "option", label="command-option-f leave focus preview"), "leave-focus-preview hotkey")
        if leave_hotkeyed.get("previewFocusMode") != unfocused.get("previewFocusMode"):
            raise AssertionError(f"second focus hotkey did not restore the pre-hotkey state: {unfocused.get('previewFocusMode')} -> {leave_hotkeyed}")
        if leave_hotkeyed.get("previewFocusMode"):
            editing_ready = self.assert_key_counter("previewFocusToggleCount", leave_hotkeyed, lambda: self.key(3, "command", "option", label="command-option-f leave focus before editing probes"), "leave-focus-before-editing hotkey")
            if editing_ready.get("previewFocusMode"):
                raise AssertionError(f"Preview Focus remained active before editing probes: {editing_ready}")
        # Capture the arrow baseline only after playback/menu/focus diagnostics:
        # those sections intentionally seek and toggle state and must not make
        # the navigation predicate depend on stale time.
        arrow_start = float(self.report(required=True).get("currentTime", 0))
        arrow_frame = press_arrow_until(124, (), "right-arrow frame step", lambda value: value > arrow_start + 0.005)
        arrow_second = press_arrow_until(124, ("shift",), "shift-right-arrow second step", lambda value: value > arrow_frame + 0.45)
        press_arrow_until(123, (), "left-arrow frame step", lambda value: value < arrow_second)

        # Move the playhead deterministically into the first clip, split through
        # the rail, then heal the boundary through the adjacent rail command.
        # A direct slider scrub avoids depending on accumulated playback time.
        self.seek_with_playback_slider(2.8)
        rail_x = 99
        structure_before_split = self.report(required=True)
        starts_before_split = [float(v) for v in structure_before_split.get("clipSourceStarts", [])]
        ends_before_split = [float(v) for v in structure_before_split.get("clipSourceEnds", [])]
        self.click_and_assert_count("clipCount", rail_x, self.rail_y("split"), "rail split")
        # Splitting selects the right-hand piece (useful for deleting a tail).
        # Select the left piece before Heal so the test proves that the exact
        # newly-created cut is healed rather than merely restoring the clip count
        # by merging the right-hand piece into the following original clip.
        _, _, split_clip_y, _ = self.timeline_geometry()
        self.click(self.timeline_x(1.0), split_clip_y, "select left split piece")
        self.click_and_assert_count("clipCount", rail_x, self.rail_y("heal"), "rail heal")
        healed = self.report(required=True)
        starts_after_heal = [float(v) for v in healed.get("clipSourceStarts", [])]
        ends_after_heal = [float(v) for v in healed.get("clipSourceEnds", [])]
        if len(starts_after_heal) != len(starts_before_split) or len(ends_after_heal) != len(ends_before_split) or any(abs(a - b) > 0.05 for a, b in zip(starts_before_split, starts_after_heal)) or any(abs(a - b) > 0.05 for a, b in zip(ends_before_split, ends_after_heal)):
            raise AssertionError(f"heal did not restore the exact pre-split clip structure: {(starts_before_split, ends_before_split)} -> {(starts_after_heal, ends_after_heal)}")

        # Direct timeline manipulation: body click seeks/selects, right-edge drag
        # trims as one undoable gesture, and a body drag reorders the two clips.
        _, _, clip_y, zoom_y = self.timeline_geometry()
        state_before = self.report(required=True)
        duration_before = float(state_before.get("duration", 0))
        first_end = float(state_before.get("clipSourceEnds", [1])[0]) - float(state_before.get("clipSourceStarts", [0])[0])
        first_center = first_end / 2
        self.click(self.timeline_x(first_center), clip_y, "timeline clip body")
        deadline = time.time() + 3
        while time.time() < deadline:
            current = float(self.report(required=True).get("currentTime", -1))
            if abs(current - first_center) < 0.35:
                break
            time.sleep(0.2)
        else:
            raise AssertionError(f"clip body click did not seek near {first_center}: {self.report(required=True)}")

        # The clip context menu is a separate AppKit menu window. Open it with
        # a real secondary click, keep the capture as documentation evidence,
        # then dismiss it without choosing a destructive item.
        windows_before_menu = self.raw_window_count()
        self.right_click(self.timeline_x(first_center), clip_y, "timeline clip context menu")
        windows_with_menu = self.raw_window_count()
        menu_items = self.axfind("Duplicate Clip")
        self.screenshot("probe-timeline-context-menu.png", full_screen=True)
        menu_target = next((item for item in menu_items if item.get("enabled", True) and float(item.get("width", 0)) > 4 and float(item.get("height", 0)) > 4), None)
        if not menu_target:
            self.key(53, label="escape dismiss context menu")
            raise AssertionError(f"clip context menu did not expose a clickable Duplicate Clip item: windows {windows_before_menu} -> {windows_with_menu}, items={menu_items}")
        menu_count_before = int(self.report(required=True).get("clipCount", 0))
        menu_duration_before = self.document_duration()
        menu_x = float(menu_target["x"]) + float(menu_target["width"]) / 2
        menu_y = float(menu_target["y"]) + float(menu_target["height"]) / 2
        output = self.helper_cmd("click", menu_x, menu_y)
        self.log.append({"action": "click", "label": "context menu duplicate clip", "x": round(menu_x, 1), "y": round(menu_y, 1), "output": output})
        deadline = time.time() + 4
        while time.time() < deadline:
            if int(self.report(required=True).get("clipCount", 0)) == menu_count_before + 1:
                break
            time.sleep(0.2)
        else:
            raise AssertionError(f"context menu Duplicate Clip did not duplicate: {menu_count_before} -> {self.report(required=True).get('clipCount')}")
        self.key(51, label="delete context-menu duplicate")
        deadline = time.time() + 4
        while time.time() < deadline:
            current_after_delete = self.report(required=True)
            if int(current_after_delete.get("clipCount", 0)) == menu_count_before and abs(self.document_duration(current_after_delete) - menu_duration_before) < 0.08:
                break
            time.sleep(0.2)
        else:
            raise AssertionError(f"delete did not remove the context-menu duplicate cleanly: count {menu_count_before}, duration {menu_duration_before} -> {self.report(required=True)}")
        # Headless menu tracking can leave an invisible mouse shield after the
        # command already fired. Escape is what a user would press to dismiss a
        # stuck menu; it is harmless when the menu closed normally.
        self.key(53, label="escape after context menu duplicate")
        left_edge_x = self.timeline_x(0)
        before_duration = self.document_duration()
        ax_left_trim = self.ax_center_local("timeline.clip.trim-left") or (left_edge_x + 12, clip_y)
        self.drag(ax_left_trim[0], ax_left_trim[1], ax_left_trim[0] + 60, ax_left_trim[1], "timeline left-edge trim")
        # Synthetic HID delivery on the virtualized runner is asynchronous. As
        # with toggle keys, one physical drag gets one long observation window;
        # polling immediately can mistake a still-queued gesture for a failure.
        left_trimmed_duration = before_duration
        trim_deadline = time.time() + 5
        while time.time() < trim_deadline:
            left_trimmed_duration = self.document_duration()
            if left_trimmed_duration < before_duration - 0.25:
                break
            time.sleep(0.2)
        if left_trimmed_duration >= before_duration - 0.25:
            raise AssertionError(f"timeline left-edge drag did not trim duration: {before_duration} -> {left_trimmed_duration}")
        self.key(6, "command", label="command-z undo left trim")
        deadline = time.time() + 5
        while time.time() < deadline:
            restored_left = self.document_duration()
            if abs(restored_left - before_duration) < 0.08:
                break
            time.sleep(0.2)
        else:
            raise AssertionError(f"undo did not restore left trim before the right-edge probe: {before_duration} -> {restored_left}")
        self.wait_for_composition_settled("undo left trim")

        edge_x = self.timeline_x(first_end)
        before_duration = self.document_duration()
        self.drag(edge_x - 12, clip_y, edge_x - 92, clip_y, "timeline right-edge trim")
        trimmed_duration = before_duration
        trim_deadline = time.time() + 5
        while time.time() < trim_deadline:
            trimmed_duration = self.document_duration()
            if trimmed_duration < before_duration - 0.25:
                break
            time.sleep(0.2)
        if trimmed_duration >= before_duration - 0.25:
            raise AssertionError(f"timeline edge drag did not trim duration: {before_duration} -> {trimmed_duration}")
        self.key(6, "command", label="command-z undo trim")
        deadline = time.time() + 3
        while time.time() < deadline:
            restored = self.document_duration()
            if abs(restored - before_duration) < 0.08:
                break
            time.sleep(0.2)
        else:
            raise AssertionError(f"undo did not restore trim duration: {before_duration} -> {restored}")
        self.wait_for_composition_settled("undo right trim")

        zoom_state = self.report(required=True)
        zoom_start = float(zoom_state.get("firstZoomStart", -1))
        zoom_end = float(zoom_state.get("firstZoomEnd", -1))
        if zoom_start >= 0 and zoom_end > zoom_start:
            zoom_x = self.timeline_x((zoom_start + zoom_end) / 2)
            self.drag(zoom_x, zoom_y, zoom_x + 100, zoom_y, "timeline zoom lane drag")
            # HID drags are sometimes delivered as a late coalesced batch on the
            # virtualized runner. Never resend the gesture; give the one real
            # drag enough time to finish instead of creating a false negative.
            deadline = time.time() + 8
            while time.time() < deadline:
                moved_start = float(self.report(required=True).get("firstZoomStart", -1))
                if abs(moved_start - zoom_start) > 0.2:
                    break
                time.sleep(0.2)
            else:
                raise AssertionError(f"zoom lane body drag did not move timing: {zoom_start} -> {moved_start}")
            self.screenshot("probe-timeline-overlay-drag.png")
            self.key(6, "command", label="command-z undo zoom lane drag")
            deadline = time.time() + 4
            while time.time() < deadline:
                restored_zoom = self.report(required=True)
                if abs(float(restored_zoom.get("firstZoomStart", -1)) - zoom_start) < 0.08 and abs(float(restored_zoom.get("firstZoomEnd", -1)) - zoom_end) < 0.08:
                    break
                time.sleep(0.2)
            else:
                raise AssertionError(f"undo did not restore zoom lane timing before edge resize: {restored_zoom}")
            self.wait_for_composition_settled("undo zoom lane drag")

            zoom_right_edge = self.timeline_x(zoom_end)
            self.drag(zoom_right_edge - 10, zoom_y, zoom_right_edge + 40, zoom_y, "timeline zoom edge resize")
            deadline = time.time() + 8
            while time.time() < deadline:
                resized_end = float(self.report(required=True).get("firstZoomEnd", -1))
                if resized_end > zoom_end + 0.15:
                    break
                time.sleep(0.2)
            else:
                raise AssertionError(f"zoom lane edge drag did not resize timing: {zoom_end} -> {resized_end}")
            self.key(6, "command", label="command-z undo zoom edge resize")
            self.wait_for_composition_settled("undo zoom edge resize")

        order_before = self.report(required=True).get("clipOrder", [])
        body_x = self.timeline_x(first_center)
        self.drag(body_x, clip_y, body_x + 500, clip_y, "timeline clip reorder")
        # As with overlay lanes, a fast HID drag can arrive as one late batch.
        # Observe the single physical gesture for a long window instead of
        # re-dragging and potentially reordering twice.
        deadline = time.time() + 8
        while time.time() < deadline:
            order_after = self.report(required=True).get("clipOrder", [])
            if order_before and order_after and order_after[0] != order_before[0]:
                break
            time.sleep(0.2)
        else:
            raise AssertionError("timeline clip body drag did not reorder clips")
        self.screenshot("probe-timeline-reorder.png")
        reordered = self.report(required=True)
        self.assert_change("clipOrder", reordered, lambda: self.key(123, "command", "option", label="command-option-left reorder clip back"), "command-option-left clip reorder")

        # Duplicate/delete shortcuts operate on the selected clip and are safe
        # here because duplication itself selects the disposable copy.
        before = self.report(required=True)
        self.assert_change("clipCount", before, lambda: self.key(2, "command", label="command-d duplicate"), "command-d duplicate")
        duplicated = self.report(required=True)
        self.assert_change("clipCount", duplicated, lambda: self.key(51, label="delete selected duplicate"), "delete-selected-clip key")

        # Upper layer controls are visible without scrolling in the deterministic
        # 1440×900 probe window. Fixture already contains one item of several of
        # these kinds, so count increments prove the actual button action ran.
        self.click_and_assert_count("zoomCount", rail_x, self.rail_y("zoom"), "rail add zoom")

        # Save-overwrite is safe in this fixture because --open supplied a real
        # package URL. After the zoom insertion it must clear the dirty state
        # without presenting a save panel.
        before = self.report(required=True)
        self.click_target("rail.save", rail_x, self.rail_y("save"), "rail save")
        deadline = time.time() + 4
        while time.time() < deadline and self.report(required=True).get("hasUnsavedChanges", True):
            time.sleep(0.2)
        if self.report(required=True).get("hasUnsavedChanges", True):
            raise AssertionError("rail save click did not clear the dirty project state")
        self.screenshot("probe-save-overwrite.png")

        self.click_target("rail.auto-zoom", rail_x, self.rail_y("auto"), "rail automatic zoom")
        # Reveal the lower rail and click the remaining creation controls. The
        # exact scroll amount is deliberately generous: at the end stop SwiftUI
        # clamps the scroll position, making the bottom layout deterministic.
        for _ in range(14):
            self.scroll_rail(-8)
        # At the scroll end the upper layer controls are still part of the same
        # rail content; accessibility geometry is preferred, while these fallback
        # rows remain close on both the constrained GitHub runner and larger Macs.
        self.click_and_assert_count("cameraLayoutCount", rail_x, self.rail_y("camera", end=True), "rail camera")
        self.click_and_assert_count("maskCount", rail_x, self.rail_y("mask", end=True), "rail mask")
        self.click_and_assert_count("cursorSegmentCount", rail_x, self.rail_y("cursor", end=True), "rail cursor")
        lower_positions = {
            "captionCount": (self.rail_y("caption", end=True), "rail caption"),
            "shortcutCount": (self.rail_y("keys", end=True), "rail shortcut keys"),
            "titleCardCount": (self.rail_y("title", end=True), "rail title"),
            "annotationCount": (self.rail_y("callout", end=True), "rail callout"),
        }
        for key, (y, label) in lower_positions.items():
            self.click_and_assert_count(key, rail_x, y, label)
        # Arrow and spotlight share annotationCount; assert only that the count
        # increases across the pair because either one can consume the first hit.
        self.click_and_assert_count("annotationCount", rail_x, self.rail_y("arrow", end=True), "rail arrow")
        self.click_and_assert_count("annotationCount", rail_x, self.rail_y("spotlight", end=True), "rail spotlight")

        # Save the now-rich fixture through the native Cmd+S menu shortcut so
        # compact/medium relaunches and documentation captures exercise the same
        # layered timeline rather than only the first saved edit.
        self.key(1, "command", label="command-s save rich project")
        deadline = time.time() + 8
        while time.time() < deadline:
            if not self.report(required=True).get("hasUnsavedChanges"):
                break
            time.sleep(0.3)
        else:
            raise AssertionError("command-s did not save the rich probe project")

        self.probe_speaker_notes_focus()

        # Timeline magnification controls are compact icon buttons; use both and
        # require the model value to move in the correct direction.
        before = self.report(required=True)
        timeline_right = self.width - (304 if self.width >= 1240 else 264) - 14
        zoom_in_x = timeline_right - 7
        zoom_out_x = zoom_in_x - 104
        self.assert_change("timelineMagnification", before, lambda: self.click_target("timeline.zoom-in", zoom_in_x, self.height - 166, "timeline zoom in"), "timeline-zoom-in click", ax_query="timeline.zoom-in")
        enlarged = self.report(required=True)
        if enlarged.get("timelineMagnification", 1) <= before.get("timelineMagnification", 1):
            raise AssertionError("timeline zoom-in did not increase magnification")
        self.screenshot("probe-timeline-magnification.png")
        self.assert_change("timelineMagnification", enlarged, lambda: self.click_target("timeline.zoom-out", zoom_out_x, self.height - 166, "timeline zoom out"), "timeline-zoom-out click", ax_query="timeline.zoom-out")
        magnification_before_hotkey = self.report(required=True)
        self.assert_change("timelineMagnification", magnification_before_hotkey, lambda: self.key(24, "command", "shift", label="command-shift-equals timeline zoom in"), "command-plus timeline magnification")
        magnification_enlarged_hotkey = self.report(required=True)
        self.assert_change("timelineMagnification", magnification_enlarged_hotkey, lambda: self.key(24, "command", label="command-equals timeline zoom in"), "command-equals timeline magnification")
        magnification_equals_hotkey = self.report(required=True)
        self.assert_change("timelineMagnification", magnification_equals_hotkey, lambda: self.key(27, "command", label="command-minus timeline zoom out"), "command-minus timeline magnification")

        # Keyboard coverage: split uses Cmd+B and undo/redo use the native menu
        # equivalents, while remaining safe outside text fields.
        before = self.report(required=True)
        self.assert_change("clipCount", before, lambda: self.key(11, "command", label="command-b split"), "command-b split")
        split_state = self.report(required=True)
        self.assert_change("clipCount", split_state, lambda: self.key(6, "command", label="command-z undo"), "command-z undo")
        undone = self.report(required=True)
        self.assert_change("clipCount", undone, lambda: self.key(6, "command", "shift", label="command-shift-z redo"), "command-shift-z redo")

        # Return the chrome to its ordinary resting state for the primary
        # documentation capture. Magnification and lower-rail scrolling were
        # deliberately exercised above, but editor-main should show the default
        # dense timeline and the Create/Edit controls rather than test scaffolding.
        if float(self.report(required=True).get("timelineMagnification", 1)) > 1.01:
            self.click_target("timeline.zoom-out", self.width - 415, self.height - 166, "restore default timeline magnification")
        for _ in range(14):
            self.scroll_rail(8)
        self.screenshot("probe-after-clicks.png")

        # Documentation captures use the same physical scroll input as a user.
        # The inspector is several thousand points tall, so one screenshot cannot
        # honestly represent cursor, title, annotation, audio and export controls
        # at once. Capture each section where it actually lives before continuing
        # to the export/share bottom. These captures are non-destructive: they do
        # not open file pickers or start analysis/recording actions.
        self.capture_inspector_section("Show re-rendered cursor", "cursor inspector", "probe-inspector-cursor.png")
        self.capture_inspector_section("Click effects", "click-effects inspector", "probe-inspector-click-effects.png")
        self.capture_inspector_section("Click color", "click-sound inspector", "probe-inspector-click-sounds.png")
        self.capture_inspector_section("Apply title cards", "title-card inspector", "probe-inspector-title.png")
        self.capture_inspector_section("Apply annotations", "annotation inspector", "probe-inspector-annotations.png")
        self.capture_inspector_section("Auto duck music", "audio mastering inspector", "probe-inspector-audio.png")

        # Capture the lower inspector as documentation evidence too: export,
        # audio and sharing controls are otherwise below the fold even in a
        # large editor window.
        # Line-unit scroll events are aggressively coalesced by the headless
        # window server. Use a few intentionally large wheel deltas and let the
        # ScrollView clamp at the bottom rather than relying on exact distance.
        for _ in range(8):
            self.scroll_inspector(-240)
        self.screenshot("probe-inspector-bottom.png")

        # The top format picker is a real NSPopUpButton rather than a static
        # export label. Open it with the physical mouse, move through the menu
        # with hardware key events and capture the codec-specific inspector state.
        format_before = self.report(required=True)
        def choose_webm():
            self.choose_export_format("webm", "WEBM", 125, 4, "export format choose webm")
        webm_state = self.assert_change("exportFormat", format_before, choose_webm, "export-format-picker webm")
        if webm_state.get("exportFormat") != "webm":
            raise AssertionError(f"format picker landed on the wrong value: {webm_state.get('exportFormat')}")
        # At the clamped bottom the Format row itself is just above the visible
        # scroll viewport. Bring the codec-specific explanatory text into view so
        # the documentation capture proves WebM/APNG controls rather than looking
        # identical to the MP4 export section.
        self.scroll_ax_into_view("WebM uses", "webm export controls")
        self.screenshot("probe-export-webm-controls.png")
        def choose_mp4():
            self.choose_export_format("mp4", "MP4", 126, 4, "export format choose mp4")
        mp4_state = self.assert_change("exportFormat", webm_state, choose_mp4, "export-format-picker mp4")
        if mp4_state.get("exportFormat") != "mp4":
            raise AssertionError(f"format picker did not restore MP4: {mp4_state.get('exportFormat')}")

        for _ in range(8):
            self.scroll_inspector(240)

        # End-to-end export through the real toolbar and save panel. The panel
        # already defaults beside the fixture package; Enter accepts that output.
        export_x = self.width - 60
        windows_before_export = self.raw_window_count()
        ignored_owners = {"OpenStudio Native", "Dock", "Finder", "Window Server"}
        windows_with_panel = windows_before_export
        center_hits = []
        foreign_panels = []
        panel_visible = False
        for attempt in range(3):
            self.click_target("top.export", export_x, 61, "toolbar export" if attempt == 0 else f"toolbar export retry {attempt + 1}")
            deadline = time.time() + 8
            while time.time() < deadline:
                windows_with_panel = self.raw_window_count()
                if windows_before_export >= 0 and windows_with_panel > windows_before_export:
                    panel_visible = True
                    break
                try:
                    center_hits = json.loads(self.helper_cmd("hitwindows", 960, 540) or "[]")
                except Exception as error:
                    center_hits = [{"error": str(error)}]
                foreign_panels = [hit for hit in center_hits if hit.get("owner") not in ignored_owners]
                if foreign_panels:
                    panel_visible = True
                    break
                time.sleep(0.25)
            if panel_visible:
                break
            if attempt < 2:
                self.log.append({"action": "event-retry", "label": "toolbar export"})
        self.log.append({"action": "export-save-panel-windows", "windowCountBefore": windows_before_export, "windowCountAfter": windows_with_panel, "centerHits": center_hits, "foreignPanels": foreign_panels})
        if not panel_visible:
            raise AssertionError(f"export save panel did not appear: {windows_before_export} -> {windows_with_panel}, center hits={center_hits}")
        time.sleep(0.3)
        self.key(36, label="accept export save panel")
        deadline = time.time() + 120
        exported_path = ""
        while time.time() < deadline:
            if self.process.poll() is not None:
                raise AssertionError(f"application exited during export (exit {self.process.returncode})")
            current = self.report(required=True)
            exported_path = current.get("lastExportedPath", "")
            if exported_path and not current.get("isExporting"):
                break
            if current.get("lastError"):
                raise AssertionError(f"toolbar export failed: {current['lastError']}")
            time.sleep(0.5)
        if not exported_path or not Path(exported_path).exists() or Path(exported_path).stat().st_size < 20_000:
            raise AssertionError(f"toolbar export did not produce a media file: {exported_path!r}")
        self.screenshot("probe-export-complete.png")

        self.probe_recording_roundtrip()

        final = self.report(required=True)
        if final.get("lastError"):
            raise AssertionError(f"UI probe surfaced application error: {final['lastError']}")
        fallbacks = [entry for entry in self.log if entry.get("accessibilityFallback")]
        if fallbacks:
            labels = ", ".join(str(entry.get("assertion", "unknown")) for entry in fallbacks)
            raise AssertionError(f"synthetic clicks were swallowed and required AXPress fallback: {labels}")
        return final

    def rail_positions(self):
        compact = self.width < 1120
        if not compact:
            # Measured SwiftUI layout in content-scroll coordinates. Save wraps
            # its two-line subtitle slightly taller on macOS, which shifts every
            # following row; using the measured positions keeps the coordinate
            # fallback honest even when Accessibility geometry is unavailable.
            positions = {
                "screen": 68, "import": 130, "add": 192, "save": 258.5, "open": 325,
                "split": 418, "heal": 480, "zoom": 542, "auto": 604,
                "camera": 697, "mask": 759, "cursor": 821, "caption": 883,
                "keys": 945, "title": 1007, "callout": 1069, "arrow": 1131,
                "spotlight": 1193, "transcribe": 1255,
            }
            return positions, 1292

        entries = [("button", name) for name in ["screen", "import", "add", "save", "open", "split", "heal", "zoom", "auto", "camera", "mask", "cursor", "caption", "keys", "title", "callout", "arrow", "spotlight", "transcribe"]]
        y = 14.0
        positions = {}
        for _, name in entries:
            positions[name] = y + 22
            y += 58
        return positions, y

    def rail_y(self, name, end=False):
        positions, total = self.rail_positions()
        rail_top = 91
        viewport = max(1, self.height - rail_top)
        offset = max(0, total - viewport) if end else 0
        return positions[name] - offset + rail_top

    def timeline_geometry(self):
        rail = 78 if self.width < 1120 else 198
        inspector = 264 if self.width < 1240 else 304
        center_width = self.width - rail - inspector
        left = rail + 14
        track_width = center_width - 28
        track_top = self.height - 141
        clip_y = track_top + 33
        zoom_y = clip_y + 31
        return left, track_width, clip_y, zoom_y

    def timeline_x(self, time_value):
        left, track_width, _, _ = self.timeline_geometry()
        duration = max(0.01, float(self.report(required=True).get("duration", 1)))
        return left + 6 + max(1, track_width - 12) * max(0, min(1, time_value / duration))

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

    def defer_failure(self, error):
        message = str(error)
        self.deferred_failures.append(message)
        self.log.append({"assertion": "deferred-probe-failure", "error": message, "passed": False})

    def write_summary(self, path, final):
        payload = {
            "final": final,
            "window": self.window,
            "log": self.log,
            "passedAssertions": sum(1 for entry in self.log if entry.get("passed") is True),
            "accessibilityFallbacks": sum(1 for entry in self.log if entry.get("accessibilityFallback")),
            "eventRetries": sum(1 for entry in self.log if entry.get("eventRetry")),
        }
        Path(path).write_text(json.dumps(payload, indent=2, sort_keys=True))


def assert_adaptive_launch_size(report, width, height, label, probe):
    # `--ui-size` is applied with NSWindow.setContentSize. contentWidth/Height
    # are therefore the requested editable viewport; contentLayoutRect can be
    # shorter when macOS materializes the unified toolbar chrome, and at very
    # compact widths that chrome can collapse again. Assert the real content
    # size exactly and use layout only as a clipping sanity check.
    content_width = float(report.get("contentWidth", 0))
    content_height = float(report.get("contentHeight", 0))
    layout_width = float(report.get("layoutWidth", 0))
    layout_height = float(report.get("layoutHeight", 0))
    if abs(content_width - width) > 4 or abs(content_height - height) > 4:
        raise AssertionError(f"{label} adaptive layout did not reach requested content dimensions: content {content_width}x{content_height}, layout {layout_width}x{layout_height}, window {probe.width}x{probe.height}")
    if layout_width < width - 4 or layout_height < height - 36:
        raise AssertionError(f"{label} adaptive layout is clipped beyond normal macOS chrome: content {content_width}x{content_height}, layout {layout_width}x{layout_height}")


def key_expression(keycode, modifiers=()):
    # AppleScript's raw key-code form can drop unmodified arrow keys inside
    # headless runner sessions. The historical ASCII control-character form
    # takes System Events' normal keyboard-input path and is the primary route;
    # key codes remain correct for ordinary keys and command-letter shortcuts.
    arrows = {123: 28, 124: 29, 125: 31, 126: 30}
    if int(keycode) in arrows:
        return f"keystroke (ASCII character {arrows[int(keycode)]})"
    return f"key code {int(keycode)}"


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
        if os.environ.get("UI_PROBE_MODE") == "speaker-focus":
            probe.wait_for_editable(timeout=30)
            probe.geometry()
            deadline = time.time() + 5
            while time.time() < deadline:
                activation_state = probe.report(required=True)
                if activation_state.get("windowKey") and activation_state.get("applicationActive"):
                    break
                probe.helper_cmd("activate", probe.process.pid)
                time.sleep(0.3)
            probe.click_target("preview.focus", probe.width - 235, 61, "quick focus preview prelude")
            time.sleep(0.8)
            probe.click_target("preview.focus", probe.width - 235, 61, "quick leave focus preview prelude")
            time.sleep(0.8)
            probe.probe_speaker_notes_focus()
            probe.write_summary(work / "ui-probe-summary.json", {"mode": "speaker-focus", "report": probe.report()})
            print("native-ui-probe ok")
            return
        final = probe.probe_editor()
        probe.stop()

        # Independent launches verify the adaptive breakpoints in the real AppKit
        # layout rather than relying on static width calculations.
        probe.launch(project=project, width=980, height=640)
        probe.wait_for_editable(timeout=30)
        # Relaunches start with empty in-process filmstrip caches. Let the three
        # asynchronous frame decodes finish so adaptive documentation proves the
        # real thumbnail previews rather than a still-loading dark clip shell.
        time.sleep(2.0)
        probe.geometry()
        compact_layout = probe.report(required=True)
        assert_adaptive_launch_size(compact_layout, 980, 640, "compact", probe)
        compact_before = probe.report(required=True)
        probe.assert_change("previewFocusMode", compact_before, lambda: probe.click_target("preview.focus", 980 - 235, 61, "compact focus preview"), "compact-focus-preview click", ax_query="preview.focus")
        probe.screenshot("probe-compact-focus.png")
        compact_focused = probe.report(required=True)
        probe.assert_change("previewFocusMode", compact_focused, lambda: probe.click_target("preview.focus", 980 - 235, 61, "compact leave focus preview"), "compact-leave-focus-preview click", ax_query="preview.focus")
        # Capture the ordinary compact layout only after the focus round-trip.
        # Besides verifying the adaptive controls, those physical interactions
        # give cold in-process filmstrip decodes enough time to populate both
        # clips, making the documentation capture represent the settled UI.
        probe.screenshot("probe-compact.png")
        # Compact mode collapses the rail to icons; prove those smaller adaptive
        # targets still perform the same editing action rather than merely fit.
        probe.click_and_assert_count("zoomCount", 39, probe.rail_y("zoom"), "rail add zoom")
        compact = probe.report(required=True)
        probe.stop()

        probe.launch(project=project, width=1180, height=720)
        probe.wait_for_editable(timeout=30)
        time.sleep(2.0)
        probe.geometry()
        medium_layout = probe.report(required=True)
        assert_adaptive_launch_size(medium_layout, 1180, 720, "medium", probe)
        probe.screenshot("probe-medium.png")
        probe.stop()

        probe.launch(project=None, width=1440, height=900, empty=True)
        time.sleep(1.0)
        probe.geometry()
        empty_report = probe.report(required=True)
        if empty_report.get("canEdit") or empty_report.get("duration") != 0:
            raise AssertionError(f"empty launch unexpectedly exposed editing state: {empty_report}")
        probe.screenshot("probe-empty.png")
        probe.stop()

        fallbacks = [entry for entry in probe.log if entry.get("accessibilityFallback")]
        if fallbacks:
            labels = ", ".join(str(entry.get("assertion", "unknown")) for entry in fallbacks)
            raise AssertionError(f"synthetic clicks were swallowed and required AXPress fallback: {labels}")
        final_payload = {**final, "compact": compact, "deferredFailures": probe.deferred_failures}
        probe.write_summary(work / "ui-probe-summary.json", final_payload)
        if probe.deferred_failures:
            raise AssertionError("deferred probe failures: " + " | ".join(probe.deferred_failures))
        print("native-ui-probe ok")
    except Exception as error:
        try:
            probe.write_summary(work / "ui-probe-summary.json", {"error": str(error), "report": probe.report()})
        except Exception:
            pass
        raise
    finally:
        probe.stop()


if __name__ == "__main__":
    main()
