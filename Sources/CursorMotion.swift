import Foundation
import CoreGraphics

struct CursorMotionPoint: Equatable {
    var time: Double
    var x: Double
    var y: Double
}

enum CursorMotion {
    static func playbackEvents(_ events: [InteractionEvent], clips: [TimelineClip]) -> [InteractionEvent] {
        events.compactMap { event in
            guard let playbackTime = TimelineMapper.playbackTime(forSourceTime: event.time, in: clips) else { return nil }
            var copy = event
            copy.time = playbackTime
            return copy
        }.sorted { $0.time < $1.time }
    }

    static func positionEvents(_ events: [InteractionEvent]) -> [InteractionEvent] {
        events.filter { $0.type == .mouseMove || $0.type == .click || $0.type == .mouseDown || $0.type == .mouseUp || $0.type == .scroll || $0.type == .keyDown }
            .sorted { $0.time < $1.time }
    }

    private static func upperBound(_ events: [InteractionEvent], time: Double) -> Int {
        var low = 0
        var high = events.count
        while low < high {
            let mid = (low + high) / 2
            if events[mid].time <= time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    static func rawPosition(at time: Double, events: [InteractionEvent]) -> CursorMotionPoint? {
        guard let first = events.first, let last = events.last else { return nil }
        if time <= first.time { return CursorMotionPoint(time: time, x: first.x, y: first.y) }
        if time >= last.time { return CursorMotionPoint(time: time, x: last.x, y: last.y) }
        let nextIndex = upperBound(events, time: time)
        guard nextIndex > 0, nextIndex < events.count else {
            return CursorMotionPoint(time: time, x: last.x, y: last.y)
        }
        let a = events[nextIndex - 1]
        let b = events[nextIndex]
        let span = max(0.0001, b.time - a.time)
        let ratio = max(0, min(1, (time - a.time) / span))
        return CursorMotionPoint(
            time: time,
            x: a.x + (b.x - a.x) * ratio,
            y: a.y + (b.y - a.y) * ratio
        )
    }

    /// Offline non-causal smoothing: a small centered weighted window removes hand jitter without
    /// making the pointer trail behind the action. `amount` blends the raw and smoothed path.
    static func smoothedPosition(at time: Double, events: [InteractionEvent], amount: Double) -> CursorMotionPoint? {
        guard let raw = rawPosition(at: time, events: events) else { return nil }
        let blend = max(0, min(1, amount))
        guard blend > 0.01, events.count > 3 else { return raw }
        let window = 0.035 + 0.12 * blend
        let offsets = [-window, -window * 2 / 3, -window / 3, 0, window / 3, window * 2 / 3, window]
        let weights = [1.0, 2.0, 4.0, 8.0, 4.0, 2.0, 1.0]
        var sx = 0.0
        var sy = 0.0
        var sw = 0.0
        for (offset, weight) in zip(offsets, weights) {
            guard let sample = rawPosition(at: time + offset, events: events) else { continue }
            sx += sample.x * weight
            sy += sample.y * weight
            sw += weight
        }
        guard sw > 0 else { return raw }
        let cx = sx / sw
        let cy = sy / sw
        return CursorMotionPoint(
            time: time,
            x: raw.x + (cx - raw.x) * blend,
            y: raw.y + (cy - raw.y) * blend
        )
    }

    static func velocity(at time: Double, events: [InteractionEvent]) -> CGVector {
        let delta = 0.08
        guard let before = rawPosition(at: max(0, time - delta), events: events),
              let after = rawPosition(at: time + delta, events: events),
              after.time != before.time else { return .zero }
        return CGVector(dx: (after.x - before.x) / (2 * delta), dy: (after.y - before.y) / (2 * delta))
    }

    static func idleOpacity(at time: Double, events: [InteractionEvent], enabled: Bool, delay: Double) -> Double {
        guard enabled, !events.isEmpty else { return 1 }
        let moveEvents = events.filter { $0.type == .mouseMove || $0.type == .scroll || $0.type == .click || $0.type == .mouseDown || $0.type == .keyDown }
        guard let first = moveEvents.first else { return 1 }
        if time < first.time { return 1 }
        guard let previous = moveEvents.filter({ $0.time <= time }).last else { return 1 }
        let elapsed = time - previous.time
        let idleAfter = max(0.4, delay)
        guard elapsed > idleAfter else { return 1 }
        return max(0, 1 - (elapsed - idleAfter) / 0.5)
    }

    static func tiltDegrees(at time: Double, events: [InteractionEvent], enabled: Bool) -> Double {
        guard enabled else { return 0 }
        let velocity = velocity(at: time, events: events)
        guard abs(velocity.dx) + abs(velocity.dy) > 0.05 else { return 0 }
        // A lean, not a full rotation: horizontal travel dominates the perceived arrow tilt.
        return max(-14, min(14, velocity.dx * 9 - velocity.dy * 2))
    }

    static func followedCenter(baseX: Double, baseY: Double, cursor: CursorMotionPoint?, deadZone: Double, scale: Double, staysInRecording: Bool) -> (x: Double, y: Double) {
        guard let cursor else { return (baseX, baseY) }
        var cx = baseX
        var cy = baseY
        let dx = cursor.x - baseX
        let dy = cursor.y - baseY
        let distance = sqrt(dx * dx + dy * dy)
        let zone = max(0, min(0.45, deadZone))
        if distance > zone, distance > 0.0001 {
            let pull = (distance - zone) / distance * 0.85
            cx += dx * pull
            cy += dy * pull
        }
        if staysInRecording, scale > 1.001 {
            let margin = min(0.5, 0.5 / max(1, scale))
            cx = min(1 - margin, max(margin, cx))
            cy = min(1 - margin, max(margin, cy))
        }
        return (min(1, max(0, cx)), min(1, max(0, cy)))
    }
}
