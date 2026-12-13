import AppKit
import CoreGraphics

enum AreaSelector {
    static func select(showCover: Bool = true, completion: @escaping (CGRect?) -> Void) {
        guard let screen = NSScreen.main else {
            completion(nil)
            return
        }
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = AreaSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), showCover: showCover) { normalized in
            window.orderOut(nil)
            completion(normalized)
        }
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private final class AreaSelectionView: NSView {
    private var start: NSPoint?
    private var current: NSPoint?
    private let completion: (CGRect?) -> Void
    private let showCover: Bool
    private var finished = false

    init(frame frameRect: NSRect, showCover: Bool, completion: @escaping (CGRect?) -> Void) {
        self.completion = completion
        self.showCover = showCover
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(showCover ? 0.24 : 0.015).setFill()
        bounds.fill()
        guard let start, let current else {
            drawHelp()
            return
        }
        let rect = normalizedRect(from: start, to: current)
        NSColor.white.withAlphaComponent(0.12).setFill()
        rect.fill()
        NSColor(calibratedRed: 0.36, green: 0.52, blue: 1, alpha: 1).setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        path.lineWidth = 2
        path.stroke()
        drawHelp()
    }

    private func drawHelp() {
        let text = "Drag to select recording area • Esc to cancel" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        let rect = NSRect(x: (bounds.width - size.width) / 2 - 16, y: bounds.height - 64, width: size.width + 32, height: 34)
        NSColor.black.withAlphaComponent(0.68).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
        text.draw(at: NSPoint(x: rect.minX + 16, y: rect.minY + 8), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = NSEvent.mouseLocation
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = NSEvent.mouseLocation
        guard !finished, let start, let current else { return }
        finished = true
        let rect = normalizedRect(from: start, to: current)
        guard rect.width >= 12, rect.height >= 12 else {
            completion(nil)
            return
        }
        completion(normalizedToDisplay(rect))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !finished {
            finished = true
            completion(nil)
        }
    }

    private func normalizedRect(from start: NSPoint, to end: NSPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    private func normalizedToDisplay(_ rect: CGRect) -> CGRect {
        let display = CGDisplayBounds(CGMainDisplayID())
        let x = (rect.minX - display.minX) / display.width
        let width = rect.width / display.width
        let top = display.maxY - rect.maxY
        let y = (top - display.minY) / display.height
        let height = rect.height / display.height
        return CGRect(
            x: max(0, min(0.98, x)),
            y: max(0, min(0.98, y)),
            width: max(0.02, min(1, width)),
            height: max(0.02, min(1, height))
        )
    }
}
