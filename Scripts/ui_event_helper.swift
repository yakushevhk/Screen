import AppKit
import CoreGraphics
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(2)
}

func jsonString(_ object: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
          let string = String(data: data, encoding: .utf8) else { return "{}" }
    return string
}

func windows(pid: pid_t) {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        print("[]")
        return
    }
    let windows = raw.compactMap { item -> [String: Any]? in
        guard let ownerPID = item[kCGWindowOwnerPID as String] as? Int, ownerPID == Int(pid) else { return nil }
        let bounds = item[kCGWindowBounds as String] as? [String: Any] ?? [:]
        return [
            "id": item[kCGWindowNumber as String] as? Int ?? 0,
            "owner": item[kCGWindowOwnerName as String] as? String ?? "",
            "name": item[kCGWindowName as String] as? String ?? "",
            "layer": item[kCGWindowLayer as String] as? Int ?? 0,
            "x": bounds["X"] as? Double ?? 0,
            "y": bounds["Y"] as? Double ?? 0,
            "width": bounds["Width"] as? Double ?? 0,
            "height": bounds["Height"] as? Double ?? 0
        ]
    }
    print(jsonString(windows))
}

func hitWindows(x: Double, y: Double) {
    let options: CGWindowListOption = [.optionOnScreenOnly]
    guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        print("[]")
        return
    }
    let point = CGPoint(x: x, y: y)
    let hits = raw.compactMap { item -> [String: Any]? in
        guard let bounds = item[kCGWindowBounds as String] as? [String: Any],
              let left = bounds["X"] as? Double,
              let top = bounds["Y"] as? Double,
              let width = bounds["Width"] as? Double,
              let height = bounds["Height"] as? Double,
              CGRect(x: left, y: top, width: width, height: height).contains(point) else { return nil }
        return [
            "id": item[kCGWindowNumber as String] as? Int ?? 0,
            "pid": item[kCGWindowOwnerPID as String] as? Int ?? 0,
            "owner": item[kCGWindowOwnerName as String] as? String ?? "",
            "name": item[kCGWindowName as String] as? String ?? "",
            "layer": item[kCGWindowLayer as String] as? Int ?? 0,
            "x": left,
            "y": top,
            "width": width,
            "height": height
        ]
    }
    print(jsonString(hits))
}

func activate(pid: pid_t) {
    guard let app = NSRunningApplication(processIdentifier: pid) else { fail("process not found") }
    print(app.activate(options: []))
}

func screenCaptureAccess() {
    print(CGPreflightScreenCaptureAccess())
}

func eventSource() -> CGEventSource? {
    CGEventSource(stateID: .hidSystemState)
}

func post(_ event: CGEvent?) {
    guard let event else { fail("could not create CGEvent") }
    event.post(tap: .cghidEventTap)
}

func postMouse(_ event: CGEvent?, targetPID: pid_t?) {
    guard let event else { fail("could not create CGEvent") }
    if let targetPID {
        event.postToPid(targetPID)
    } else {
        post(event)
    }
}

func click(x: Double, y: Double, doubleClick: Bool = false, right: Bool = false, targetPID: pid_t? = nil) {
    let point = CGPoint(x: x, y: y)
    let source = eventSource()
    let button: CGMouseButton = right ? .right : .left
    // Force a real hit-test refresh even when repeated probes use the same
    // target. Posting another move to the unchanged cursor position can be
    // coalesced away by the headless WindowServer, leaving stale hit routing
    // from window activation or an earlier layout generation.
    postMouse(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x + 2, y: y + 2), mouseButton: button), targetPID: targetPID)
    usleep(45_000)
    postMouse(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button), targetPID: targetPID)
    // Let the window server finish the pointer move before the button down;
    // otherwise a virtualized runner can pair the down event with stale cursor
    // position and hit whatever the pointer happened to touch previously.
    usleep(120_000)
    if let down = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: point, mouseButton: button) {
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        postMouse(down, targetPID: targetPID)
    }
    usleep(110_000)
    if let up = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button) {
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        postMouse(up, targetPID: targetPID)
    }
    if doubleClick {
        usleep(55_000)
        postMouse(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left), targetPID: targetPID)
        usleep(35_000)
        postMouse(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left), targetPID: targetPID)
    }
    // Event posting is asynchronous at the HID tap. Keep the short-lived helper
    // process alive briefly after the final event so macOS cannot drop the tail
    // of a click/key sequence merely because the posting process exited.
    usleep(220_000)
    let actual = CGEvent(source: nil)?.location ?? .zero
    print("\(right ? "right-clicked" : "clicked") \(Int(x)),\(Int(y)) cursor=\(Int(actual.x)),\(Int(actual.y))")
}

func drag(x1: Double, y1: Double, x2: Double, y2: Double) {
    let source = eventSource()
    let start = CGPoint(x: x1, y: y1)
    post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left))
    usleep(50_000)
    if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        post(down)
    }
    // Real users pause on the knob before moving. That initial tracking window
    // matters on headless/virtualized macOS, where a fast synthetic stream can
    // lose the final drag events before AppKit has entered slider tracking.
    usleep(120_000)
    // Keep synthetic motion below the virtual display's 30 Hz cadence. Faster
    // posting is aggressively coalesced by the headless WindowServer; a slow
    // human-style drag is realistic and materially more deterministic on CI.
    let steps = 50
    for index in 1...steps {
        let fraction = Double(index) / Double(steps)
        let point = CGPoint(x: x1 + (x2 - x1) * fraction, y: y1 + (y2 - y1) * fraction)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left))
        usleep(35_000)
    }
    // Hold the final position briefly before release. macOS coalesces dragged
    // events aggressively on virtualized GPUs; without this settling window the
    // last—and therefore largest—translation can still be queued behind mouse-up.
    usleep(180_000)
    if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x2, y: y2), mouseButton: .left) {
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        post(up)
    }
    usleep(70_000)
    print("dragged \(Int(x1)),\(Int(y1))->\(Int(x2)),\(Int(y2))")
}

func scroll(x: Double, y: Double, delta: Int32) {
    let point = CGPoint(x: x, y: y)
    let source = eventSource()
    post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    usleep(40_000)
    guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else {
        fail("could not create scroll event")
    }
    event.post(tap: .cghidEventTap)
    usleep(50_000)
    print("scrolled \(delta) at \(Int(x)),\(Int(y))")
}

func postKey(_ keyCode: UInt16, down isDown: Bool, flags: CGEventFlags, source: CGEventSource?, flagsChanged: Bool = false, targetPID: pid_t? = nil) {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: isDown) else {
        fail("could not create key event")
    }
    event.flags = flags
    event.timestamp = CGEventTimestamp(DispatchTime.now().uptimeNanoseconds)
    if let source {
        event.setIntegerValueField(.keyboardEventKeyboardType, value: Int64(source.keyboardType))
    }
    if flagsChanged {
        event.type = .flagsChanged
    }
    if let targetPID {
        // Keyboard events posted only to the HID tap can vanish on headless
        // runners even when posting permission is granted. Targeting the
        // editor process preserves real keyDown/keyUp delivery without
        // depending on which process happens to be frontmost at that instant.
        event.postToPid(targetPID)
    } else {
        post(event)
    }
}

func key(keyCode: UInt16, command: Bool, shift: Bool, option: Bool, targetPID: pid_t) {
    let source = eventSource()
    var flags = CGEventFlags()
    if command { flags.insert(.maskCommand) }
    if shift { flags.insert(.maskShift) }
    if option { flags.insert(.maskAlternate) }

    // Modifier keys are .flagsChanged events and carry device-specific bits in
    // addition to the generic Command/Shift/Option masks. Menu key-equivalent
    // matching follows that hardware-like state; ordinary key events with only
    // synthetic flags are ignored by macOS 15 for combinations such as ⌘⌥P.
    var activeFlags = CGEventFlags()
    var pressedModifiers: [(keyCode: UInt16, genericFlag: CGEventFlags, deviceFlag: CGEventFlags)] = []

    func pressModifier(_ keyCode: UInt16, genericFlag: CGEventFlags, deviceMask: UInt64) {
        let deviceFlag = CGEventFlags(rawValue: deviceMask)
        activeFlags.insert(genericFlag)
        activeFlags.insert(deviceFlag)
        pressedModifiers.append((keyCode, genericFlag, deviceFlag))
        postKey(keyCode, down: true, flags: activeFlags, source: source, flagsChanged: true, targetPID: targetPID)
        usleep(25_000)
    }

    if command { pressModifier(55, genericFlag: .maskCommand, deviceMask: UInt64(NX_DEVICELCMDKEYMASK)) }
    if shift { pressModifier(56, genericFlag: .maskShift, deviceMask: UInt64(NX_DEVICELSHIFTKEYMASK)) }
    if option { pressModifier(58, genericFlag: .maskAlternate, deviceMask: UInt64(NX_DEVICELALTKEYMASK)) }

    postKey(keyCode, down: true, flags: activeFlags.isEmpty ? flags : activeFlags, source: source, targetPID: targetPID)
    usleep(35_000)
    postKey(keyCode, down: false, flags: activeFlags.isEmpty ? flags : activeFlags, source: source, targetPID: targetPID)
    usleep(35_000)

    for modifier in pressedModifiers.reversed() {
        activeFlags.remove(modifier.genericFlag)
        activeFlags.remove(modifier.deviceFlag)
        postKey(modifier.keyCode, down: false, flags: activeFlags, source: source, flagsChanged: true, targetPID: targetPID)
        usleep(20_000)
    }
    usleep(90_000)
    print("key \(keyCode)")
}



func typeText(_ text: String, targetPID: pid_t) {
    let source = eventSource()
    let utf16 = Array(text.utf16)
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
        fail("could not create unicode key event")
    }
    utf16.withUnsafeBufferPointer { buffer in
        down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
        up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
    }
    down.postToPid(targetPID)
    usleep(30_000)
    up.postToPid(targetPID)
    usleep(70_000)
    print("typed \(text.count) characters")
}

func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func axPoint(_ element: AXUIElement) -> CGPoint {
    guard let raw = axAttribute(element, "AXPosition"), CFGetTypeID(raw) == AXValueGetTypeID() else { return .zero }
    var point = CGPoint.zero
    AXValueGetValue((raw as! AXValue), .cgPoint, &point)
    return point
}

func axSize(_ element: AXUIElement) -> CGSize {
    guard let raw = axAttribute(element, "AXSize"), CFGetTypeID(raw) == AXValueGetTypeID() else { return .zero }
    var size = CGSize.zero
    AXValueGetValue((raw as! AXValue), .cgSize, &size)
    return size
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    guard let raw = axAttribute(element, "AXChildren") else { return [] }
    return (raw as? [AXUIElement]) ?? []
}

func axTextAttributes(_ element: AXUIElement) -> [String: String] {
    var values: [String: String] = [:]
    for key in ["AXIdentifier", "AXRole", "AXRoleDescription", "AXTitle", "AXDescription", "AXHelp", "AXValue", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXMenuItemCmdVirtualKey", "AXMenuItemCmdGlyph"] {
        if let value = axAttribute(element, key) {
            if let string = value as? String {
                values[key] = string
            } else if let number = value as? NSNumber {
                values[key] = number.stringValue
            }
        }
    }
    return values
}

func axCollect(root: AXUIElement, query: String?, depth: Int = 0, results: inout [[String: Any]]) {
    guard depth <= 13, results.count < 2500 else { return }
    let texts = axTextAttributes(root)
    let point = axPoint(root)
    let size = axSize(root)
    let searchable = texts.values.joined(separator: " ").lowercased()
    if query == nil || searchable.contains(query!.lowercased()) {
        var item: [String: Any] = [
            "x": point.x,
            "y": point.y,
            "width": size.width,
            "height": size.height,
            "depth": depth
        ]
        for (key, value) in texts { item[key] = value }
        var enabled: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, "AXEnabled" as CFString, &enabled) == .success, let boolValue = enabled as? Bool {
            item["enabled"] = boolValue
        }
        results.append(item)
    }
    for child in axChildren(root) {
        axCollect(root: child, query: query, depth: depth + 1, results: &results)
    }
}

func axFind(pid: pid_t, query: String?) {
    let root = AXUIElementCreateApplication(pid)
    var results: [[String: Any]] = []
    axCollect(root: root, query: query, results: &results)
    print(jsonString(results))
}

func axPressElement(_ element: AXUIElement, query: String, depth: Int = 0) -> Bool {
    guard depth <= 13 else { return false }
    let texts = axTextAttributes(element)
    if texts.values.joined(separator: " ").lowercased().contains(query.lowercased()) {
        var enabled: CFTypeRef?
        let isEnabled = AXUIElementCopyAttributeValue(element, "AXEnabled" as CFString, &enabled) != .success || ((enabled as? Bool) ?? true)
        if isEnabled && AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
            return true
        }
    }
    for child in axChildren(element) {
        if axPressElement(child, query: query, depth: depth + 1) { return true }
    }
    return false
}

func axPress(pid: pid_t, query: String) {
    let root = AXUIElementCreateApplication(pid)
    print(axPressElement(root, query: query))
}

func axMoveWindow(pid: pid_t, x: Double, y: Double) {
    let root = AXUIElementCreateApplication(pid)
    for child in axChildren(root) {
        let texts = axTextAttributes(child)
        guard texts["AXRole"] == "AXWindow" else { continue }
        var point = CGPoint(x: x, y: y)
        guard let value = AXValueCreate(.cgPoint, &point) else {
            print(false)
            return
        }
        print(AXUIElementSetAttributeValue(child, "AXPosition" as CFString, value) == .success)
        return
    }
    print(false)
}

func displays() {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    print(jsonString([["width": bounds.width, "height": bounds.height, "x": bounds.origin.x, "y": bounds.origin.y]]))
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else { fail("usage: ui-event-helper windows|activate|click|double-click|drag|scroll|key ...") }
switch arguments[1] {
case "windows":
    guard arguments.count >= 3, let pid = pid_t(arguments[2]) else { fail("windows requires pid") }
    windows(pid: pid)
case "hitwindows":
    guard arguments.count >= 4, let x = Double(arguments[2]), let y = Double(arguments[3]) else { fail("hitwindows requires x y") }
    hitWindows(x: x, y: y)
case "activate":
    guard arguments.count >= 3, let pid = pid_t(arguments[2]) else { fail("activate requires pid") }
    activate(pid: pid)
case "click", "double-click", "right-click":
    guard arguments.count >= 4, let x = Double(arguments[2]), let y = Double(arguments[3]) else { fail("click requires x y") }
    let targetPID = arguments.count >= 5 ? pid_t(arguments[4]) : nil
    click(x: x, y: y, doubleClick: arguments[1] == "double-click", right: arguments[1] == "right-click", targetPID: targetPID)
case "drag":
    guard arguments.count >= 6, let x1 = Double(arguments[2]), let y1 = Double(arguments[3]), let x2 = Double(arguments[4]), let y2 = Double(arguments[5]) else { fail("drag requires x1 y1 x2 y2") }
    drag(x1: x1, y1: y1, x2: x2, y2: y2)
case "scroll":
    guard arguments.count >= 5, let x = Double(arguments[2]), let y = Double(arguments[3]), let delta = Int32(arguments[4]) else { fail("scroll requires x y delta") }
    scroll(x: x, y: y, delta: delta)
case "axtrusted":
    print(AXIsProcessTrusted())
case "postaccess":
    print(CGPreflightPostEventAccess())
case "screenaccess":
    screenCaptureAccess()
case "axdump":
    guard arguments.count >= 3, let pid = pid_t(arguments[2]) else { fail("axdump requires pid") }
    axFind(pid: pid, query: nil)
case "axfind":
    guard arguments.count >= 4, let pid = pid_t(arguments[2]) else { fail("axfind requires pid query") }
    axFind(pid: pid, query: arguments[3])
case "axpress":
    guard arguments.count >= 4, let pid = pid_t(arguments[2]) else { fail("axpress requires pid query") }
    axPress(pid: pid, query: arguments[3])
case "axmove":
    guard arguments.count >= 5, let pid = pid_t(arguments[2]), let x = Double(arguments[3]), let y = Double(arguments[4]) else { fail("axmove requires pid x y") }
    axMoveWindow(pid: pid, x: x, y: y)
case "screens":
    displays()
case "type":
    guard arguments.count >= 4, let targetPID = pid_t(arguments.last ?? "") else { fail("type requires text and target pid") }
    typeText(arguments[2], targetPID: targetPID)
case "key":
    guard arguments.count >= 4, let keyCode = UInt16(arguments[2]), let targetPID = pid_t(arguments.last ?? "") else { fail("key requires keyCode and target pid") }
    let modifiers = arguments[3..<(arguments.count - 1)]
    key(
        keyCode: keyCode,
        command: modifiers.contains("command"),
        shift: modifiers.contains("shift"),
        option: modifiers.contains("option"),
        targetPID: targetPID
    )
default:
    fail("unknown command \(arguments[1])")
}
