import Foundation

/// Converts non-destructive capture-time drawing telemetry into editable timeline objects.
///
/// The recorder overlay is intentionally presenter feedback only. Strokes and privacy
/// rectangles are stored as normalized interaction events while recording, then converted
/// here when the captured media is imported. Keeping this conversion pure and separate from
/// StudioState makes the timing/geometry behavior executable in lightweight command-line
/// verification without needing Screen Recording permission.
enum CaptureDrawingConverter {
    static func edits(from events: [InteractionEvent], duration: Double) -> (annotations: [AnnotationSegment], masks: [MaskSegment]) {
        var annotations: [AnnotationSegment] = []
        var masks: [MaskSegment] = []
        func clampedStart(_ time: Double) -> Double { min(max(0, time), max(0, duration - 0.05)) }
        func closeOpenEdits(at time: Double) {
            let closeTime = min(max(0, time), duration)
            for index in annotations.indices where annotations[index].end > closeTime {
                annotations[index].end = max(annotations[index].start + 0.2, closeTime)
            }
            for index in masks.indices where masks[index].end > closeTime {
                masks[index].end = max(masks[index].start + 0.2, closeTime)
            }
        }

        for event in events.sorted(by: { $0.time < $1.time }) {
            let start = clampedStart(event.time)
            switch event.type {
            case .drawPen:
                guard event.points.count > 1 else { continue }
                annotations.append(AnnotationSegment(start: start, end: duration, kind: .freehand, points: event.points, style: .accent, size: 1.1))
            case .drawRectangle:
                let x = min(event.x, event.endX)
                let y = min(event.y, event.endY)
                let width = abs(event.endX - event.x)
                let height = abs(event.endY - event.y)
                guard width > 0.005, height > 0.005 else { continue }
                annotations.append(AnnotationSegment(start: start, end: duration, kind: .rectangle, x: x + width / 2, y: y + height / 2, width: width, height: height, style: .accent, size: 1.1))
            case .drawArrow:
                annotations.append(AnnotationSegment(start: start, end: duration, kind: .arrow, x: event.x, y: event.y, endX: event.endX, endY: event.endY, style: .accent, size: 1.1))
            case .drawPrivacy:
                let x = min(event.x, event.endX)
                let y = min(event.y, event.endY)
                let width = abs(event.endX - event.x)
                let height = abs(event.endY - event.y)
                guard width > 0.005, height > 0.005 else { continue }
                masks.append(MaskSegment(start: start, end: duration, x: x, y: y, width: width, height: height, kind: .blur, strength: 22))
            case .drawSpotlight:
                let x = min(event.x, event.endX)
                let y = min(event.y, event.endY)
                let width = abs(event.endX - event.x)
                let height = abs(event.endY - event.y)
                guard width > 0.005, height > 0.005 else { continue }
                annotations.append(AnnotationSegment(start: start, end: duration, kind: .spotlight, x: x + width / 2, y: y + height / 2, width: width, height: height, style: .accent, size: 1.1, dim: 0.68))
            case .drawText:
                let text = event.keys?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !text.isEmpty else { continue }
                // Text captured during recording is stored as a semantic editable
                // annotation, not rasterized ink. Estimate a useful initial box from
                // string length; the editor can freely reposition/resize it later.
                let estimatedWidth = min(0.46, max(0.14, Double(text.count) * 0.011))
                annotations.append(AnnotationSegment(start: start, end: duration, kind: .text, x: event.x, y: event.y, width: estimatedWidth, height: 0.09, text: text, style: .accent, size: 1.1))
            case .drawClear:
                closeOpenEdits(at: event.time)
            case .drawUndo:
                let lastAnnotation = annotations.indices.max(by: { annotations[$0].start < annotations[$1].start })
                let lastMask = masks.indices.max(by: { masks[$0].start < masks[$1].start })
                if let annotationIndex = lastAnnotation {
                    if let maskIndex = lastMask, masks[maskIndex].start > annotations[annotationIndex].start {
                        masks.remove(at: maskIndex)
                    } else {
                        annotations.remove(at: annotationIndex)
                    }
                } else if let maskIndex = lastMask {
                    masks.remove(at: maskIndex)
                }
            default:
                continue
            }
        }
        return (annotations, masks)
    }
}
