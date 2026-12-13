import Foundation

struct AutoZoomPlanOptions {
    var sensitivity: Double = 0.5
    var preferredScale: Double = 1.8
    var openingWide: Double = 2.5
    var closingWide: Double = 1.0
    var stopClickGuard: Double = 1.0
}

/// Deterministic automatic-zoom shot planner based on interaction telemetry.
/// It preserves wide opening/closing beats, clusters nearby actions, fits zoom depth
/// to the spatial spread, enforces minimum holds, and avoids rapid zoom yo-yos.
enum AutoZoomPlanner {
    private struct Interest {
        var start: Double
        var end: Double
        var x: Double
        var y: Double
        var weight: Double
    }

    private struct Shot {
        var start: Double
        var end: Double
        var scale: Double
        var centerX: Double
        var centerY: Double
        var weight: Double
    }

    static func generate(events sourceEvents: [InteractionEvent], clips: [TimelineClip], duration: Double, existingZooms: [ZoomSegment], options: AutoZoomPlanOptions = AutoZoomPlanOptions()) -> [ZoomSegment] {
        guard duration > 2.5 else { return [] }
        let events = CursorMotion.playbackEvents(sourceEvents, clips: clips)
        let sensitivity = max(0, min(1, options.sensitivity))
        // Long-form recordings get cinematic wide opening/closing beats. Short clips
        // scale those beats down so automatic zoom remains useful in sub-minute demos.
        var options = options
        options.openingWide = min(options.openingWide, max(0.35, duration * 0.18))
        options.closingWide = min(options.closingWide, max(0.25, duration * 0.12))
        options.stopClickGuard = min(options.stopClickGuard, max(0.15, duration * 0.1))
        let ignoreAfter = max(0, duration - options.stopClickGuard)
        var interests = clickInterests(events: events, ignoreAfter: ignoreAfter)
        interests += typingInterests(events: events, sensitivity: sensitivity)
        interests += hoverInterests(events: events)
        if sensitivity >= 0.55 {
            interests += dwellInterests(events: events, sensitivity: sensitivity)
        }
        if sensitivity >= 0.75 {
            interests += scrollInterests(events: events)
        }
        interests = interests
            .filter { $0.end > options.openingWide * 0.35 && $0.start < duration - options.closingWide * 0.25 }
            .sorted { $0.start < $1.start }
        guard !interests.isEmpty else { return [] }

        var shots = planShots(interests: interests, duration: duration, options: options)
        shots = resolveAgainstExisting(shots: shots, existing: existingZooms)
        return shots.map { shot in
            ZoomSegment(
                start: shot.start,
                end: shot.end,
                scale: shot.scale,
                centerX: shot.centerX,
                centerY: shot.centerY,
                followCursor: true,
                followDeadZone: 0.18,
                origin: .automatic,
                staysInRecording: true
            )
        }.sorted { $0.start < $1.start }
    }

    private static func clickInterests(events: [InteractionEvent], ignoreAfter: Double) -> [Interest] {
        events.filter { $0.type == .click || $0.type == .mouseDown }
            .filter { $0.time < ignoreAfter }
            .map { Interest(start: $0.time - 0.5, end: $0.time + 1.5, x: $0.x, y: $0.y, weight: 1.0) }
    }

    private static func hoverInterests(events: [InteractionEvent]) -> [Interest] {
        events.filter { $0.type == .hover }.map {
            Interest(start: $0.time - 0.35, end: $0.time + 1.25, x: $0.x, y: $0.y, weight: max(0.15, min(1, $0.strength)))
        }
    }

    private static func typingInterests(events: [InteractionEvent], sensitivity: Double) -> [Interest] {
        let keys = events.filter { $0.type == .keyDown }.sorted { $0.time < $1.time }
        let minimumKeys = sensitivity > 0.66 ? 2 : sensitivity > 0.33 ? 3 : 5
        var result: [Interest] = []
        var burst: [InteractionEvent] = []
        var lastClick: InteractionEvent?

        func flush() {
            guard burst.count >= minimumKeys, let first = burst.first, let last = burst.last else {
                burst.removeAll()
                return
            }
            let focus = lastClick ?? last
            result.append(Interest(start: first.time - 0.45, end: last.time + 1.1, x: focus.x, y: focus.y, weight: 0.85))
            burst.removeAll()
        }

        for key in keys {
            if let last = burst.last, key.time - last.time > 1.4 { flush() }
            if burst.isEmpty {
                lastClick = events.filter { ($0.type == .click || $0.type == .mouseDown) && $0.time <= key.time }.last
            }
            burst.append(key)
        }
        flush()
        return result
    }

    private static func dwellInterests(events: [InteractionEvent], sensitivity: Double) -> [Interest] {
        let moves = events.filter { $0.type == .mouseMove }.sorted { $0.time < $1.time }
        guard moves.count > 2 else { return [] }
        let minimumRest = 1.7 - 0.65 * sensitivity
        var result: [Interest] = []
        var travelStart = moves[0]
        for (a, b) in zip(moves, moves.dropFirst()) {
            let rest = b.time - a.time
            guard rest >= minimumRest else { continue }
            let dx = a.x - travelStart.x
            let dy = a.y - travelStart.y
            if sqrt(dx * dx + dy * dy) > 0.08 {
                result.append(Interest(start: a.time - 0.3, end: a.time + min(rest, 2.2), x: a.x, y: a.y, weight: 0.45))
            }
            travelStart = b
        }
        return result
    }

    private static func scrollInterests(events: [InteractionEvent]) -> [Interest] {
        let scrolls = events.filter { $0.type == .scroll }.sorted { $0.time < $1.time }
        var result: [Interest] = []
        var cluster: [InteractionEvent] = []
        func flush() {
            guard cluster.count >= 2, let first = cluster.first, let last = cluster.last else {
                cluster.removeAll()
                return
            }
            result.append(Interest(start: first.time - 0.3, end: last.time + 0.8, x: last.x, y: last.y, weight: 0.35))
            cluster.removeAll()
        }
        for scroll in scrolls {
            if let last = cluster.last, scroll.time - last.time > 1.2 { flush() }
            cluster.append(scroll)
        }
        flush()
        return result
    }

    private static func fittingScale(xs: [Double], ys: [Double], preferred: Double) -> Double {
        guard xs.count > 1 else { return preferred }
        let margin = 0.24
        let spread = max((xs.max() ?? 0.5) - (xs.min() ?? 0.5), (ys.max() ?? 0.5) - (ys.min() ?? 0.5)) + margin
        let candidates = [1.25, 1.5, 1.8, 2.2, 3.5, 5.0]
        let fit = candidates.filter { $0 * spread <= 1.0 }.max() ?? 1.25
        return max(1.25, min(preferred, fit))
    }

    private static func transitionDuration(scale: Double) -> Double {
        min(1.45, max(0.45, 0.6 + 0.55 * log(max(1, scale))))
    }

    private static func planShots(interests: [Interest], duration: Double, options: AutoZoomPlanOptions) -> [Shot] {
        var clusters: [[Interest]] = []
        for interest in interests {
            if var last = clusters.last,
               interest.start - (last.map(\.end).max() ?? 0) <= 3.0 {
                let xs = last.map(\.x) + [interest.x]
                let ys = last.map(\.y) + [interest.y]
                if fittingScale(xs: xs, ys: ys, preferred: options.preferredScale) >= 1.25 {
                    last.append(interest)
                    clusters[clusters.count - 1] = last
                    continue
                }
            }
            clusters.append([interest])
        }

        var shots: [Shot] = []
        for cluster in clusters {
            let weight = cluster.map(\.weight).reduce(0, +)
            guard weight >= 0.65 else { continue }
            let xs = cluster.map(\.x)
            let ys = cluster.map(\.y)
            let centerX = xs.reduce(0, +) / Double(xs.count)
            let centerY = ys.reduce(0, +) / Double(ys.count)
            let scale = fittingScale(xs: xs, ys: ys, preferred: options.preferredScale)
            let ramp = transitionDuration(scale: scale)
            let firstStart = cluster.map(\.start).min() ?? 0
            let lastEnd = cluster.map(\.end).max() ?? 0
            let earliest = max(0, options.openingWide + ramp * 0.35)
            let latest = max(earliest, duration - options.closingWide - ramp * 0.35)
            var start = max(earliest, firstStart)
            var end = min(latest, lastEnd)
            if end - start < 1.8 {
                let midpoint = (start + end) / 2
                start = max(earliest, midpoint - 0.9)
                end = min(latest, start + 1.8)
            }
            guard end - start >= 1.2 else { continue }
            shots.append(Shot(start: start, end: end, scale: scale, centerX: centerX, centerY: centerY, weight: weight))
        }

        // No yo-yo: merge adjacent shots when they fit together; otherwise keep the stronger one.
        var resolved: [Shot] = []
        for shot in shots {
            if let previous = resolved.last {
                let gap = shot.start - previous.end
                if gap < 1.5 {
                    let xs = [previous.centerX, shot.centerX]
                    let ys = [previous.centerY, shot.centerY]
                    let mergedScale = fittingScale(xs: xs, ys: ys, preferred: options.preferredScale)
                    if mergedScale >= 1.25 {
                        let totalWeight = previous.weight + shot.weight
                        resolved[resolved.count - 1] = Shot(
                            start: previous.start,
                            end: max(previous.end, shot.end),
                            scale: mergedScale,
                            centerX: (previous.centerX * previous.weight + shot.centerX * shot.weight) / totalWeight,
                            centerY: (previous.centerY * previous.weight + shot.centerY * shot.weight) / totalWeight,
                            weight: totalWeight
                        )
                        continue
                    }
                    if previous.weight >= shot.weight { continue }
                    resolved.removeLast()
                }
            }
            resolved.append(shot)
        }
        return resolved
    }

    private static func resolveAgainstExisting(shots: [Shot], existing: [ZoomSegment]) -> [Shot] {
        let manual = existing.filter { $0.origin == .manual }
        return shots.filter { shot in
            !manual.contains { zoom in
                shot.start < zoom.end + 0.8 && zoom.start < shot.end + 0.8
            }
        }
    }
}
