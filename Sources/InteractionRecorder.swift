import Foundation
import CoreGraphics
import AppKit

final class InteractionRecorder: NSObject, @unchecked Sendable {
    private var events: [InteractionEvent] = []
    private var startTime: CFTimeInterval = 0
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var lastMouseMoveTime: CFTimeInterval = 0
    private(set) var startTimestamp: CFTimeInterval = 0
    private var isPaused = false
    private var pauseStartTime: CFTimeInterval = 0
    private var pausedDuration: CFTimeInterval = 0
    private var capturesSemanticUIElements = false
    private var lastSemanticSampleTime: CFTimeInterval = -1
    private var lastSemanticHoverElement: SemanticUIElement?

    func start(captureSemanticUIElements: Bool = false) -> Bool {
        _ = stop()
        events = []
        capturesSemanticUIElements = captureSemanticUIElements
        lastSemanticSampleTime = -1
        lastSemanticHoverElement = nil
        startTime = CACurrentMediaTime()
        startTimestamp = startTime
        lastMouseMoveTime = 0
        isPaused = false
        pauseStartTime = 0
        pausedDuration = 0

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: interactionEventCallback,
            userInfo: userInfo
        ) else { return false }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        if paused {
            pauseStartTime = CACurrentMediaTime()
        } else {
            pausedDuration += max(0, CACurrentMediaTime() - pauseStartTime)
        }
        isPaused = paused
    }

    func currentInteractionTime() -> Double {
        max(0, CACurrentMediaTime() - startTime - pausedDuration)
    }

    func recordMarker() {
        guard !isPaused else { return }
        events.append(InteractionEvent(time: currentInteractionTime(), type: .marker, x: 0.5, y: 0.5))
    }

    var suppressesKeyboardEvents = false

    func recordDrawing(type: InteractionEventType, startTime: Double, x: Double, y: Double, endX: Double, endY: Double, points: [NormalizedPoint] = [], keys: String? = nil) {
        guard !isPaused else { return }
        events.append(InteractionEvent(time: max(0, startTime), type: type, x: x, y: y, keys: keys, endX: endX, endY: endY, points: points))
    }

    func recordDrawingClear() {
        guard !isPaused else { return }
        events.append(InteractionEvent(time: currentInteractionTime(), type: .drawClear, x: 0.5, y: 0.5))
    }

    func recordDrawingUndo() {
        guard !isPaused else { return }
        events.append(InteractionEvent(time: currentInteractionTime(), type: .drawUndo, x: 0.5, y: 0.5))
    }

    func stop() -> [InteractionEvent] {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        runLoopSource = nil
        eventTap = nil
        return events.sorted { $0.time < $1.time }
    }

    fileprivate func record(type: CGEventType, event: CGEvent) {
        guard !isPaused else { return }
        let now = CACurrentMediaTime() - startTime - pausedDuration
        let location = event.location
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let x = bounds.width > 0 ? min(1, max(0, (location.x - bounds.minX) / bounds.width)) : 0.5
        let yTop = bounds.height > 0 ? min(1, max(0, (location.y - bounds.minY) / bounds.height)) : 0.5

        var semanticElement: SemanticUIElement?
        var didSampleSemanticElement = false
        if capturesSemanticUIElements {
            switch type {
            case .mouseMoved:
                if now - lastSemanticSampleTime >= 0.22 {
                    semanticElement = AccessibilityElementInspector.element(at: location, displayBounds: bounds)
                    didSampleSemanticElement = true
                    lastSemanticSampleTime = now
                }
            case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown:
                semanticElement = AccessibilityElementInspector.element(at: location, displayBounds: bounds)
                didSampleSemanticElement = true
            default:
                break
            }
        }

        switch type {
        case .mouseMoved:
            guard now - lastMouseMoveTime >= 1.0 / 30.0 else { return }
            lastMouseMoveTime = now
            events.append(InteractionEvent(time: now, type: .mouseMove, x: x, y: yTop, uiElement: semanticElement))
            if didSampleSemanticElement {
                recordSemanticHoverIfNeeded(element: semanticElement, time: now)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            events.append(InteractionEvent(time: now, type: .click, x: x, y: yTop, uiElement: semanticElement))
        case .scrollWheel:
            let dy = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            let dx = event.getDoubleValueField(.scrollWheelEventDeltaAxis2)
            events.append(InteractionEvent(time: now, type: .scroll, x: x, y: yTop, deltaX: dx, deltaY: dy, uiElement: semanticElement))
        case .keyDown:
            guard !suppressesKeyboardEvents else { return }
            events.append(InteractionEvent(time: now, type: .keyDown, x: x, y: yTop, keys: keyDescription(event), uiElement: semanticElement))
        default:
            break
        }
    }

    private func recordSemanticHoverIfNeeded(element: SemanticUIElement?, time: Double) {
        guard capturesSemanticUIElements else { return }
        guard let element, AccessibilityElementInspector.isInteractive(role: element.role) else {
            lastSemanticHoverElement = nil
            return
        }
        guard element != lastSemanticHoverElement else { return }
        lastSemanticHoverElement = element
        let strength: Double
        switch element.role {
        case "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField": strength = 0.95
        case "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXMenuButton": strength = 0.9
        case "AXLink", "AXTab", "AXSegmentedControl", "AXSwitch": strength = 0.82
        default: strength = 0.68
        }
        events.append(InteractionEvent(
            time: time,
            type: .hover,
            x: max(0, min(1, element.centerX)),
            y: max(0, min(1, element.centerY)),
            strength: strength,
            uiElement: element
        ))
    }

    private func keyDescription(_ event: CGEvent) -> String {
        var characters = [UniChar](repeating: 0, count: 8)
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: characters.count, actualStringLength: &length, unicodeString: &characters)
        let base = String(utf16CodeUnits: characters, count: length).uppercased()
        var parts: [String] = []
        let flags = event.flags
        if flags.contains(.maskControl) { parts.append("⌃") }
        if flags.contains(.maskAlternate) { parts.append("⌥") }
        if flags.contains(.maskShift) { parts.append("⇧") }
        if flags.contains(.maskCommand) { parts.append("⌘") }
        if !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(base)
        }
        return parts.joined(separator: " ")
    }
}

private let interactionEventCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let recorder = Unmanaged<InteractionRecorder>.fromOpaque(userInfo).takeUnretainedValue()
    recorder.record(type: type, event: event)
    return Unmanaged.passUnretained(event)
}
