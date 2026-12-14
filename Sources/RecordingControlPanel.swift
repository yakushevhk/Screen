import SwiftUI
import AppKit

@MainActor
final class RecordingControlPanelController {
    static let shared = RecordingControlPanelController()

    private var panel: NSPanel?
    private var hiddenWindows: [NSWindow] = []

    func show(state: StudioState, hideEditor: Bool = true) {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 430, height: 170),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.isMovableByWindowBackground = true
            panel.contentView = NSHostingView(rootView: RecordingControlView(state: state))
            self.panel = panel
        } else {
            panel?.contentView = NSHostingView(rootView: RecordingControlView(state: state))
        }
        let hasNotes = state.settings.speakerNotesShown && !state.settings.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        panel?.setContentSize(NSSize(width: hasNotes ? 470 : 382, height: hasNotes ? 204 : 90))
        positionPanel()
        if hideEditor {
            hideEditorWindows()
        }
        panel?.orderFrontRegardless()
    }

    func hideEditorOnly() {
        hideEditorWindows()
    }

    func hide() {
        DrawingOverlayController.shared.hide()
        panel?.orderOut(nil)
        for window in hiddenWindows {
            window.orderFrontRegardless()
        }
        hiddenWindows = []
    }

    private func hideEditorWindows() {
        guard hiddenWindows.isEmpty else { return }
        for window in NSApplication.shared.windows where window != panel && window.isVisible {
            hiddenWindows.append(window)
            window.orderOut(nil)
        }
    }

    private func positionPanel() {
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 12))
    }
}


enum RecordingDrawingTool: String, CaseIterable, Hashable {
    case none
    case pen
    case rectangle
    case arrow
    case text
    case privacy
    case spotlight

    var icon: String {
        switch self {
        case .none: return "nosign"
        case .pen: return "pencil.tip"
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .privacy: return "eye.slash"
        case .spotlight: return "light.max"
        }
    }

    var label: String {
        switch self {
        case .none: return "Off"
        case .pen: return "Pen"
        case .rectangle: return "Rectangle"
        case .arrow: return "Arrow"
        case .text: return "Text"
        case .privacy: return "Privacy blur"
        case .spotlight: return "Capture spotlight"
        }
    }
}

private struct LiveDrawing {
    var tool: RecordingDrawingTool
    var points: [NSPoint]
    var start: NSPoint
    var end: NSPoint
    var text: String = ""
}

private final class KeyableCapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DrawingOverlayController {
    static let shared = DrawingOverlayController()

    private var panel: NSPanel?
    private var recorder: InteractionRecorder?

    func show(tool: RecordingDrawingTool, recorder: InteractionRecorder) {
        self.recorder = recorder
        guard let screen = NSScreen.main else { return }
        if panel == nil {
            let panel = KeyableCapturePanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            // Above application windows but below the floating recording controls, so the
            // presenter can still switch tools or stop recording while the overlay is active.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.contentView = DrawingOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            self.panel = panel
        }
        panel?.setFrame(screen.frame, display: true)
        if let view = panel?.contentView as? DrawingOverlayView {
            view.frame = NSRect(origin: .zero, size: screen.frame.size)
            if tool != .text {
                view.commitTextInputIfNeeded()
            }
            view.tool = tool
            view.recorder = recorder
            view.needsDisplay = true
        }
        // Inactive drawing mode is click-through but remains visible as presenter feedback:
        // completed strokes are editable capture annotations, not temporary ink that should
        // vanish merely because the presenter switched tools.
        panel?.ignoresMouseEvents = tool == .none
        if tool == .none, (panel?.contentView as? DrawingOverlayView)?.isEmpty == true {
            panel?.orderOut(nil)
        } else {
            panel?.orderFrontRegardless()
        }
    }

    func setTool(_ tool: RecordingDrawingTool) {
        if let view = panel?.contentView as? DrawingOverlayView {
            if tool != .text {
                view.commitTextInputIfNeeded()
            }
            view.tool = tool
        }
        panel?.ignoresMouseEvents = tool == .none
    }

    func clear() {
        let view = panel?.contentView as? DrawingOverlayView
        view?.clear()
        recorder?.recordDrawingClear()
        if view?.tool == .none {
            panel?.orderOut(nil)
        }
    }

    @discardableResult
    func undo() -> Bool {
        let view = panel?.contentView as? DrawingOverlayView
        guard view?.undoLast() == true else { return false }
        recorder?.recordDrawingUndo()
        return true
    }

    func hide() {
        (panel?.contentView as? DrawingOverlayView)?.clear()
        panel?.orderOut(nil)
        recorder = nil
    }
}

private final class DrawingOverlayView: NSView, NSTextFieldDelegate {
    var tool: RecordingDrawingTool = .pen {
        didSet { needsDisplay = true }
    }
    var recorder: InteractionRecorder?
    private var drawings: [LiveDrawing] = []
    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var dragStartTime: Double = 0
    private var currentPoints: [NSPoint] = []
    private var activeTextField: NSTextField?
    private var activeTextPoint = NSPoint.zero
    private var activeTextStartTime: Double = 0
    private var escapeMonitor: Any?

    var isEmpty: Bool {
        drawings.isEmpty && dragStart == nil
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // Drawing mode is activated from a nonactivating floating control. Without
        // first-mouse acceptance, macOS consumes the presenter's first click merely to
        // activate the overlay, which made text placement appear to require a second click.
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        tool == .none ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if tool == .text {
            if activeTextField != nil {
                commitActiveTextInput()
            }
            beginTextInput(at: point)
            return
        }
        dragStart = point
        dragCurrent = point
        dragStartTime = recorder?.currentInteractionTime() ?? 0
        currentPoints = [point]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        dragCurrent = point
        if tool == .pen {
            if let last = currentPoints.last, hypot(point.x - last.x, point.y - last.y) >= 2.2 {
                currentPoints.append(point)
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard tool != .text else { return }
        let point = convert(event.locationInWindow, from: nil)
        dragCurrent = point
        guard let start = dragStart else { return }
        let finished = LiveDrawing(
            tool: tool,
            points: tool == .pen ? currentPoints + [point] : [],
            start: start,
            end: point
        )
        record(finished)
        if tool == .pen {
            if finished.points.count > 1 { drawings.append(finished) }
        } else if hypot(point.x - start.x, point.y - start.y) > 5 {
            drawings.append(finished)
        }
        dragStart = nil
        dragCurrent = nil
        currentPoints = []
        needsDisplay = true
    }

    func clear() {
        cancelActiveTextInput()
        drawings.removeAll()
        dragStart = nil
        dragCurrent = nil
        currentPoints = []
        needsDisplay = true
    }

    @discardableResult
    func undoLast() -> Bool {
        guard !drawings.isEmpty else { return false }
        drawings.removeLast()
        needsDisplay = true
        return true
    }

    private func beginTextInput(at point: NSPoint) {
        let width: CGFloat = 260
        let height: CGFloat = 34
        let x = min(max(8, point.x - width / 2), max(8, bounds.width - width - 8))
        let y = min(max(8, point.y - height / 2), max(8, bounds.height - height - 8))
        let field = NSTextField(frame: NSRect(x: x, y: y, width: width, height: height))
        field.placeholderString = "Text annotation — Enter to place"
        field.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        field.textColor = .white
        field.appearance = NSAppearance(named: .darkAqua)
        field.isBezeled = false
        field.drawsBackground = false
        field.wantsLayer = true
        field.layer?.backgroundColor = NSColor(calibratedRed: 0.04, green: 0.06, blue: 0.1, alpha: 0.94).cgColor
        field.layer?.cornerRadius = 8
        field.layer?.borderWidth = 1
        field.layer?.borderColor = NSColor(calibratedRed: 0.25, green: 0.48, blue: 1, alpha: 0.9).cgColor
        field.target = self
        field.action = #selector(commitTextInputAction(_:))
        field.delegate = self
        addSubview(field)
        activeTextField = field
        activeTextPoint = point
        activeTextStartTime = recorder?.currentInteractionTime() ?? 0
        recorder?.suppressesKeyboardEvents = true
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.cancelActiveTextInput()
            return nil
        }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    @objc private func commitTextInputAction(_ sender: NSTextField) {
        commitActiveTextInput()
    }

    func commitTextInputIfNeeded() {
        commitActiveTextInput()
    }

    private func cancelActiveTextInput() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        let field = activeTextField
        activeTextField = nil
        field?.removeFromSuperview()
        recorder?.suppressesKeyboardEvents = false
    }

    private func commitActiveTextInput() {
        guard let field = activeTextField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let point = activeTextPoint
        let startTime = activeTextStartTime
        cancelActiveTextInput()
        guard !text.isEmpty else { return }
        let drawing = LiveDrawing(tool: .text, points: [], start: point, end: point, text: text)
        drawings.append(drawing)
        dragStartTime = startTime
        record(drawing)
        needsDisplay = true
    }

    private func normalized(_ point: NSPoint) -> NormalizedPoint {
        let x = Double(point.x / max(1, bounds.width))
        let y = 1 - Double(point.y / max(1, bounds.height))
        return NormalizedPoint(
            x: min(1, max(0, x)),
            y: min(1, max(0, y))
        )
    }

    private func record(_ drawing: LiveDrawing) {
        guard let recorder else { return }
        let start = normalized(drawing.start)
        let end = normalized(drawing.end)
        switch drawing.tool {
        case .pen:
            let points = drawing.points.map(normalized)
            guard points.count > 1 else { return }
            recorder.recordDrawing(type: .drawPen, startTime: dragStartTime, x: points[0].x, y: points[0].y, endX: points.last?.x ?? end.x, endY: points.last?.y ?? end.y, points: points)
        case .rectangle:
            recorder.recordDrawing(type: .drawRectangle, startTime: dragStartTime, x: start.x, y: start.y, endX: end.x, endY: end.y)
        case .arrow:
            recorder.recordDrawing(type: .drawArrow, startTime: dragStartTime, x: start.x, y: start.y, endX: end.x, endY: end.y)
        case .privacy:
            recorder.recordDrawing(type: .drawPrivacy, startTime: dragStartTime, x: start.x, y: start.y, endX: end.x, endY: end.y)
        case .spotlight:
            recorder.recordDrawing(type: .drawSpotlight, startTime: dragStartTime, x: start.x, y: start.y, endX: end.x, endY: end.y)
        case .text:
            guard !drawing.text.isEmpty else { return }
            recorder.recordDrawing(type: .drawText, startTime: dragStartTime, x: start.x, y: start.y, endX: end.x, endY: end.y, keys: drawing.text)
        case .none:
            break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        for drawing in drawings {
            draw(drawing)
        }
        if let start = dragStart, let current = dragCurrent {
            draw(LiveDrawing(tool: tool, points: tool == .pen ? currentPoints + [current] : [], start: start, end: current))
        }
    }

    private func draw(_ drawing: LiveDrawing) {
        switch drawing.tool {
        case .pen:
            guard drawing.points.count > 1 else { return }
            let path = NSBezierPath()
            path.lineWidth = 4.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: drawing.points[0])
            for point in drawing.points.dropFirst() { path.line(to: point) }
            NSColor.white.withAlphaComponent(0.42).setStroke()
            path.lineWidth = 8
            path.stroke()
            NSColor(calibratedRed: 0.15, green: 0.42, blue: 1, alpha: 0.95).setStroke()
            path.lineWidth = 4.5
            path.stroke()
        case .rectangle:
            let rect = normalizedRect(drawing.start, drawing.end)
            NSColor(calibratedRed: 0.1, green: 0.4, blue: 1, alpha: 0.16).setFill()
            rect.fill()
            NSColor(calibratedRed: 0.1, green: 0.42, blue: 1, alpha: 0.95).setStroke()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 3
            path.stroke()
        case .arrow:
            drawArrow(from: drawing.start, to: drawing.end)
        case .privacy:
            let rect = normalizedRect(drawing.start, drawing.end)
            NSColor.black.withAlphaComponent(0.42).setFill()
            rect.fill()
            NSColor.white.withAlphaComponent(0.85).setStroke()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            path.stroke()
        case .spotlight:
            let rect = normalizedRect(drawing.start, drawing.end)
            NSColor(calibratedRed: 1, green: 0.75, blue: 0.1, alpha: 0.12).setFill()
            rect.fill()
            NSColor(calibratedRed: 1, green: 0.78, blue: 0.16, alpha: 0.95).setStroke()
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            path.lineWidth = 3
            path.stroke()
        case .text:
            guard !drawing.text.isEmpty else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18, weight: .bold),
                .foregroundColor: NSColor.white,
                .strokeColor: NSColor(calibratedRed: 0.05, green: 0.12, blue: 0.28, alpha: 0.9),
                .strokeWidth: -4
            ]
            let size = (drawing.text as NSString).size(withAttributes: attributes)
            let textRect = NSRect(x: drawing.start.x - size.width / 2, y: drawing.start.y - size.height / 2, width: size.width, height: size.height)
            let backdrop = textRect.insetBy(dx: -9, dy: -6)
            NSColor(calibratedRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.64).setFill()
            NSBezierPath(roundedRect: backdrop, xRadius: 8, yRadius: 8).fill()
            (drawing.text as NSString).draw(in: textRect.integral, withAttributes: attributes)
        case .none:
            break
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveTextInput()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // Commit when focus leaves the field as well as on Return. The overlay is a
        // nonactivating presenter surface, so relying only on action dispatch would make
        // it easy to lose a caption-like annotation when the presenter clicked onward.
        commitActiveTextInput()
    }

    private func normalizedRect(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).integral
    }

    private func drawArrow(from start: NSPoint, to end: NSPoint) {
        let path = NSBezierPath()
        path.lineWidth = 4.5
        path.lineCapStyle = .round
        path.move(to: start)
        path.line(to: end)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength: CGFloat = 15
        let spread: CGFloat = 0.55
        let left = NSPoint(x: end.x - cos(angle - spread) * headLength, y: end.y - sin(angle - spread) * headLength)
        let right = NSPoint(x: end.x - cos(angle + spread) * headLength, y: end.y - sin(angle + spread) * headLength)
        path.move(to: left)
        path.line(to: end)
        path.line(to: right)
        NSColor.white.withAlphaComponent(0.42).setStroke()
        path.lineWidth = 8
        path.stroke()
        NSColor(calibratedRed: 0.15, green: 0.42, blue: 1, alpha: 0.96).setStroke()
        path.lineWidth = 4.5
        path.stroke()
    }
}

struct RecordingControlView: View {
    @ObservedObject var state: StudioState

    var body: some View {
        let notes = state.settings.speakerNotesShown ? state.settings.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let radius: CGFloat = notes.isEmpty ? 25 : 22
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(state.recordingCountdownRemaining > 0 ? Color.yellow : (state.isRecordingPaused ? Color.orange : Color.red))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    if state.recordingCountdownRemaining > 0 {
                        Text("Starting in \(state.recordingCountdownRemaining)")
                            .font(.system(size: 11, weight: .bold))
                    } else {
                        Text(state.isRecordingPaused ? "Paused" : "Recording")
                            .font(.system(size: 11, weight: .bold))
                        if let started = state.recordingStartedAt {
                            Text(started, style: .timer)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 82, alignment: .leading)
                ControlButton(icon: state.isRecordingPaused ? "play.fill" : "pause.fill", help: "Pause/resume", action: state.toggleRecordingPause)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "bookmark.fill", help: "Marker", action: state.addRecordingMarker)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "arrow.clockwise", help: "Restart", action: state.restartRecording)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "xmark", help: "Cancel", action: state.cancelRecording)
                    .disabled(state.recordingCountdownRemaining > 0)
                Button(action: state.toggleRecording) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.red))
                }
                .buttonStyle(.plain)
                .help(state.recordingCountdownRemaining > 0 ? "Cancel countdown" : "Stop")
            }
            HStack(spacing: 8) {
                Text("Draw")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .leading)
                ForEach([RecordingDrawingTool.pen, .rectangle, .arrow, .text, .privacy, .spotlight], id: \.self) { tool in
                    DrawingToolButton(tool: tool, active: state.recordingDrawingTool == tool) {
                        state.setRecordingDrawingTool(tool)
                    }
                    .disabled(state.recordingCountdownRemaining > 0 || state.isRecordingPaused)
                }
                ControlButton(icon: "arrow.uturn.backward", help: "Undo last capture drawing", action: state.undoRecordingDrawing)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "trash", help: "Clear capture drawings", action: state.clearRecordingDrawings)
                    .disabled(state.recordingCountdownRemaining > 0)
            }
            if !state.recordingInputWarnings.isEmpty {
                // The editor window (and its status line) is hidden during
                // capture, so device/permission warnings must live in the HUD
                // or the user would never learn their mic/camera is silent.
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.yellow)
                    Text(state.recordingInputWarnings.joined(separator: " "))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                        .frame(maxWidth: 320, alignment: .leading)
                }
                .transition(.opacity)
            }
            if !notes.isEmpty {
                TeleprompterText(text: notes, startedAt: state.recordingStartedAt)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(red: 0.07, green: 0.075, blue: 0.09).opacity(0.93)))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
    }
}


private struct TeleprompterText: View {
    let text: String
    let startedAt: Date?

    var body: some View {
        SwiftUI.TimelineView(PeriodicTimelineSchedule(from: .now, by: 1.0 / 24.0)) { context in
            let start = startedAt ?? context.date
            let elapsed = max(0, context.date.timeIntervalSince(start))
            Color.clear
                .overlay(alignment: .topLeading) {
                    Text(text)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineSpacing(5)
                        .frame(width: 350, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: -CGFloat(elapsed * 18))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
        }
        .frame(width: 376, height: 88)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.055)))
    }
}

private struct DrawingToolButton: View {
    let tool: RecordingDrawingTool
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: tool.icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(active ? Color(red: 0.16, green: 0.4, blue: 1) : Color.white.opacity(0.09)))
        }
        .buttonStyle(.plain)
        .help(tool.label)
    }
}

private struct ControlButton: View {
    let icon: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.09)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
