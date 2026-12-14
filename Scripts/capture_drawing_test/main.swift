import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }
}

let stroke = [NormalizedPoint(x: 0.2, y: 0.2), NormalizedPoint(x: 0.3, y: 0.24), NormalizedPoint(x: 0.4, y: 0.2)]
let events = [
    InteractionEvent(time: 1, type: .drawPen, points: stroke),
    InteractionEvent(time: 1.4, type: .drawRectangle, x: 0.2, y: 0.2, endX: 0.5, endY: 0.4),
    InteractionEvent(time: 1.8, type: .drawArrow, x: 0.2, y: 0.6, endX: 0.5, endY: 0.7),
    InteractionEvent(time: 2.2, type: .drawPrivacy, x: 0.6, y: 0.2, endX: 0.8, endY: 0.5),
    InteractionEvent(time: 2.5, type: .drawSpotlight, x: 0.1, y: 0.1, endX: 0.3, endY: 0.3),
    InteractionEvent(time: 2.8, type: .drawText, x: 0.45, y: 0.32, keys: "Capture note"),
    InteractionEvent(time: 4, type: .drawClear),
    InteractionEvent(time: 5, type: .drawPen, points: stroke),
    InteractionEvent(time: 5.5, type: .drawUndo)
]
let converted = CaptureDrawingConverter.edits(from: events, duration: 8)
require(converted.annotations.count == 5, "expected five annotations after undo, got \(converted.annotations.count)")
require(converted.masks.count == 1, "expected one privacy mask")
require(converted.annotations[0].kind == .freehand && converted.annotations[0].points.count == 3, "freehand points did not survive conversion")
require(converted.annotations[1].kind == .rectangle && abs(converted.annotations[1].x - 0.35) < 0.0001 && abs(converted.annotations[1].width - 0.3) < 0.0001, "rectangle geometry incorrect")
require(converted.annotations[2].kind == .arrow && abs(converted.annotations[2].endX - 0.5) < 0.0001, "arrow geometry incorrect")
require(converted.annotations[3].kind == .spotlight && abs(converted.annotations[3].width - 0.2) < 0.0001, "spotlight geometry incorrect")
require(converted.annotations[4].kind == .text && converted.annotations[4].text == "Capture note" && converted.annotations[4].width > 0.13, "capture-time text did not convert to editable text")
require(abs(converted.annotations[0].end - 4) < 0.0001, "drawClear did not close the first stroke")
require(abs(converted.masks[0].end - 4) < 0.0001, "drawClear did not close the privacy mask")
print("capture-drawing-converter ok")
