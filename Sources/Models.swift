import Foundation
import CoreMedia
import CoreGraphics

struct TimelineClip: Identifiable, Codable, Hashable {
    var id = UUID()
    var mediaPath: String
    var sourceStart: Double
    var sourceEnd: Double
    var speed: Double = 1
    var volume: Double = 1
    var muted: Bool = false
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /// Timeline seconds for which this clip overlaps the next clip. Positive
    /// values create a true two-track crossfade rather than a post-processed
    /// dip/flash pasted on top of a hard cut. The value is structural timeline
    /// data, so playback, captions, cursor telemetry and export all share the
    /// same shortened overlap-aware timing through `TimelineMapper`.
    var overlapAfter: Double = 0
    /// Optional per-boundary override. Nil means the project-wide transition
    /// picker remains authoritative; a concrete value customizes only the edge
    /// after this clip. Crossfade overrides are structural and therefore also
    /// keep their duration in `overlapAfter`.
    var transitionAfter: String? = nil
    var transitionDurationAfter: Double? = nil

    var sourceDuration: Double { max(0, sourceEnd - sourceStart) }
    var playbackDuration: Double { speed > 0 ? sourceDuration / speed : sourceDuration }

    enum CodingKeys: String, CodingKey {
        case id, mediaPath, sourceStart, sourceEnd, speed, volume, muted, fadeIn, fadeOut, overlapAfter, transitionAfter, transitionDurationAfter
    }

    init(id: UUID = UUID(), mediaPath: String, sourceStart: Double, sourceEnd: Double, speed: Double = 1, volume: Double = 1, muted: Bool = false, fadeIn: Double = 0, fadeOut: Double = 0, overlapAfter: Double = 0, transitionAfter: String? = nil, transitionDurationAfter: Double? = nil) {
        self.id = id
        self.mediaPath = mediaPath
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.speed = speed
        self.volume = volume
        self.muted = muted
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.overlapAfter = overlapAfter
        self.transitionAfter = transitionAfter
        self.transitionDurationAfter = transitionDurationAfter
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        mediaPath = try container.decode(String.self, forKey: .mediaPath)
        sourceStart = try container.decodeIfPresent(Double.self, forKey: .sourceStart) ?? 0
        sourceEnd = try container.decodeIfPresent(Double.self, forKey: .sourceEnd) ?? 0
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        fadeIn = try container.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try container.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        overlapAfter = try container.decodeIfPresent(Double.self, forKey: .overlapAfter) ?? 0
        transitionAfter = try container.decodeIfPresent(String.self, forKey: .transitionAfter)
        transitionDurationAfter = try container.decodeIfPresent(Double.self, forKey: .transitionDurationAfter)
    }
}

enum ZoomOrigin: String, Codable, Hashable, CaseIterable {
    case manual
    case automatic
}

struct ZoomSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var scale: Double = 1.8
    var centerX: Double = 0.5
    var centerY: Double = 0.5
    var followCursor: Bool = false
    var followDeadZone: Double = 0.2
    var transitionIn: Double = 0
    var transitionOut: Double = 0
    var origin: ZoomOrigin = .manual
    var staysInRecording: Bool = true

    enum CodingKeys: String, CodingKey { case id, start, end, scale, centerX, centerY, followCursor, followDeadZone, transitionIn, transitionOut, origin, staysInRecording }

    init(id: UUID = UUID(), start: Double, end: Double, scale: Double = 1.8, centerX: Double = 0.5, centerY: Double = 0.5, followCursor: Bool = false, followDeadZone: Double = 0.2, transitionIn: Double = 0, transitionOut: Double = 0, origin: ZoomOrigin = .manual, staysInRecording: Bool = true) {
        self.id = id
        self.start = start
        self.end = end
        self.scale = scale
        self.centerX = centerX
        self.centerY = centerY
        self.followCursor = followCursor
        self.followDeadZone = followDeadZone
        self.transitionIn = transitionIn
        self.transitionOut = transitionOut
        self.origin = origin
        self.staysInRecording = staysInRecording
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1.8
        centerX = try container.decodeIfPresent(Double.self, forKey: .centerX) ?? 0.5
        centerY = try container.decodeIfPresent(Double.self, forKey: .centerY) ?? 0.5
        followCursor = try container.decodeIfPresent(Bool.self, forKey: .followCursor) ?? false
        followDeadZone = try container.decodeIfPresent(Double.self, forKey: .followDeadZone) ?? 0.2
        transitionIn = try container.decodeIfPresent(Double.self, forKey: .transitionIn) ?? 0
        transitionOut = try container.decodeIfPresent(Double.self, forKey: .transitionOut) ?? 0
        origin = try container.decodeIfPresent(ZoomOrigin.self, forKey: .origin) ?? .manual
        staysInRecording = try container.decodeIfPresent(Bool.self, forKey: .staysInRecording) ?? true
    }
}

enum CameraLayoutMode: String, Codable, Hashable, CaseIterable {
    case overlay
    case fullscreen
    case cutout
    case split
    case hidden
}

enum CameraAnchor: String, Codable, Hashable, CaseIterable {
    case bottomRight
    case bottomLeft
    case topRight
    case topLeft
    case center
}

enum CameraColorPreset: String, Codable, Hashable, CaseIterable {
    case natural
    case vivid
    case warm
    case cool
    case mono
}

struct CameraLayout: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var mode: CameraLayoutMode = .overlay
    var anchor: CameraAnchor = .bottomRight
    var size: Double = 0.22
    var cornerRadius: Double = 24
    var opacity: Double = 1
    var borderWidth: Double = 2
    var colorPreset: CameraColorPreset = .natural

    enum CodingKeys: String, CodingKey {
        case id, start, end, mode, anchor, size, cornerRadius, opacity, borderWidth, colorPreset
    }

    init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        mode = try container.decodeIfPresent(CameraLayoutMode.self, forKey: .mode) ?? .overlay
        anchor = try container.decodeIfPresent(CameraAnchor.self, forKey: .anchor) ?? .bottomRight
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? 0.22
        cornerRadius = try container.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 24
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        borderWidth = try container.decodeIfPresent(Double.self, forKey: .borderWidth) ?? 2
        colorPreset = try container.decodeIfPresent(CameraColorPreset.self, forKey: .colorPreset) ?? .natural
    }
}

enum CursorVisualStyle: String, Codable, Hashable, CaseIterable {
    case arrow
    case invertedArrow
    case dot
    case ring
    case crosshair
    case hand
    case beam
    case touch
    case outlineArrow
    case boldArrow
    case smallArrow
    case largeArrow
    case circle
    case hollowDot
    case target
    case precision
    case pen
    case laser
    case pointerArrow
    case thinArrow
    case curvedArrow
    case doubleArrow
    case arrowDot
    case arrowRing
    case pointerDot
    case square
    case diamond
    case triangle
    case hexagon
    case plus
    case minus
    case move
    case resizeHorizontal
    case resizeVertical
    case resizeDiagonal
    case magnifier
    case brush
    case pencil
    case highlighter
    case scissors
}

struct CursorSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var hidden: Bool = false
    var scale: Double = 1
    var rotation: Double = 0
    var style: CursorVisualStyle = .arrow


    enum CodingKeys: String, CodingKey { case id, start, end, hidden, scale, rotation, style }

    init(id: UUID = UUID(), start: Double, end: Double, hidden: Bool = false, scale: Double = 1, rotation: Double = 0, style: CursorVisualStyle = .arrow) {
        self.id = id
        self.start = start
        self.end = end
        self.hidden = hidden
        self.scale = scale
        self.rotation = rotation
        self.style = style
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        rotation = try container.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        style = try container.decodeIfPresent(CursorVisualStyle.self, forKey: .style) ?? .arrow
    }
}

enum AnnotationKind: String, Codable, Hashable, CaseIterable {
    case text
    case arrow
    case line
    case rectangle
    case ellipse
    case freehand
    case spotlight
}

enum AnnotationVisualStyle: String, Codable, Hashable, CaseIterable {
    case dark
    case light
    case accent
    case blue
}

struct AnnotationSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var kind: AnnotationKind = .text
    var x: Double = 0.5
    var y: Double = 0.5
    var endX: Double = 0.62
    var endY: Double = 0.38
    var width: Double = 0.28
    var height: Double = 0.2
    var text: String = ""
    var points: [NormalizedPoint] = []
    var style: AnnotationVisualStyle = .accent
    var size: Double = 1
    var dim: Double = 0.65

    enum CodingKeys: String, CodingKey {
        case id, start, end, kind, x, y, endX, endY, width, height, text, points, style, size, dim
    }

    init(id: UUID = UUID(), start: Double, end: Double, kind: AnnotationKind = .text, x: Double = 0.5, y: Double = 0.5, endX: Double = 0.62, endY: Double = 0.38, width: Double = 0.28, height: Double = 0.2, text: String = "", points: [NormalizedPoint] = [], style: AnnotationVisualStyle = .accent, size: Double = 1, dim: Double = 0.65) {
        self.id = id
        self.start = start
        self.end = end
        self.kind = kind
        self.x = x
        self.y = y
        self.endX = endX
        self.endY = endY
        self.width = width
        self.height = height
        self.text = text
        self.points = points
        self.style = style
        self.size = size
        self.dim = dim
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        kind = try container.decodeIfPresent(AnnotationKind.self, forKey: .kind) ?? .text
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        endX = try container.decodeIfPresent(Double.self, forKey: .endX) ?? 0.62
        endY = try container.decodeIfPresent(Double.self, forKey: .endY) ?? 0.38
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 0.28
        height = try container.decodeIfPresent(Double.self, forKey: .height) ?? 0.2
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        points = try container.decodeIfPresent([NormalizedPoint].self, forKey: .points) ?? []
        style = try container.decodeIfPresent(AnnotationVisualStyle.self, forKey: .style) ?? .accent
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? 1
        dim = try container.decodeIfPresent(Double.self, forKey: .dim) ?? 0.65
    }

    func opacity(at time: Double) -> Double {
        let fade = min(0.18, max(0.04, (end - start) / 3))
        return max(0, min(1, min((time - start) / fade, (end - time) / fade)))
    }
}

enum MaskKind: String, Codable, Hashable, CaseIterable {
    case blur
    case pixelate
    case blackout
}

struct MaskSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var x: Double = 0.4
    var y: Double = 0.4
    var width: Double = 0.2
    var height: Double = 0.12
    var kind: MaskKind = .blur
    var strength: Double = 18


    enum CodingKeys: String, CodingKey { case id, start, end, x, y, width, height, kind, strength }

    init(id: UUID = UUID(), start: Double, end: Double, x: Double = 0.4, y: Double = 0.4, width: Double = 0.2, height: Double = 0.12, kind: MaskKind = .blur, strength: Double = 18) {
        self.id = id
        self.start = start
        self.end = end
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.kind = kind
        self.strength = strength
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.4
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.4
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 0.2
        height = try container.decodeIfPresent(Double.self, forKey: .height) ?? 0.12
        kind = try container.decodeIfPresent(MaskKind.self, forKey: .kind) ?? .blur
        strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 18
    }
}

struct CaptionSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
    var fontSize: Double = 44
    var positionY: Double = 0.86


    enum CodingKeys: String, CodingKey { case id, start, end, text, fontSize, positionY }

    init(id: UUID = UUID(), start: Double, end: Double, text: String, fontSize: Double = 44, positionY: Double = 0.86) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.fontSize = fontSize
        self.positionY = positionY
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 44
        positionY = try container.decodeIfPresent(Double.self, forKey: .positionY) ?? 0.86
    }
}


enum TitleCardTemplate: String, Codable, Hashable, CaseIterable {
    case intro
    case outro
    case lowerThird
    case centered
    case minimal
    case glass
    case bold
}

struct TitleCardSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var title: String
    var subtitle: String = ""
    var template: TitleCardTemplate = .lowerThird
    var x: Double = 0.5
    var y: Double = 0.72
    var size: Double = 1
    var accentHex: String = "#FFFFFF"
    var dim: Double = 0.42

    enum CodingKeys: String, CodingKey { case id, start, end, title, subtitle, template, x, y, size, accentHex, dim }

    init(id: UUID = UUID(), start: Double, end: Double, title: String, subtitle: String = "", template: TitleCardTemplate = .lowerThird, x: Double = 0.5, y: Double = 0.72, size: Double = 1, accentHex: String = "#FFFFFF", dim: Double = 0.42) {
        self.id = id
        self.start = start
        self.end = end
        self.title = title
        self.subtitle = subtitle
        self.template = template
        self.x = x
        self.y = y
        self.size = size
        self.accentHex = accentHex
        self.dim = dim
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        template = try container.decodeIfPresent(TitleCardTemplate.self, forKey: .template) ?? .lowerThird
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.72
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? 1
        accentHex = try container.decodeIfPresent(String.self, forKey: .accentHex) ?? "#FFFFFF"
        dim = try container.decodeIfPresent(Double.self, forKey: .dim) ?? 0.42
    }

    func opacity(at time: Double) -> Double {
        let fade = min(0.34, max(0.08, (end - start) / 4))
        return max(0, min(1, min((time - start) / fade, (end - time) / fade)))
    }
}

struct ShortcutOverlay: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var keys: String


    enum CodingKeys: String, CodingKey { case id, start, end, keys }

    init(id: UUID = UUID(), start: Double, end: Double, keys: String) {
        self.id = id
        self.start = start
        self.end = end
        self.keys = keys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end) ?? 0
        keys = try container.decodeIfPresent(String.self, forKey: .keys) ?? ""
    }
}

enum AudioSegmentKind: String, Codable, Hashable, CaseIterable {
    case recording
    case microphone
    case system
    case music
    case voiceover
}

/// A volume automation point in playback seconds relative to the beginning of
/// its audio segment. Values are multiplicative gain (1 = unchanged). Keeping
/// times segment-relative means moving `insertAt` does not detach automation
/// from the musical/voiceover material it was authored against.
struct VolumeKeyframe: Identifiable, Codable, Hashable {
    var id = UUID()
    var time: Double
    var volume: Double = 1

    enum CodingKeys: String, CodingKey { case id, time, volume }

    init(id: UUID = UUID(), time: Double, volume: Double = 1) {
        self.id = id
        self.time = time
        self.volume = volume
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        time = try container.decodeIfPresent(Double.self, forKey: .time) ?? 0
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
    }
}

struct AudioSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    var mediaPath: String
    var sourceStart: Double
    var sourceEnd: Double
    var insertAt: Double
    var speed: Double = 1
    var volume: Double = 1
    var kind: AudioSegmentKind = .music
    var volumeKeyframes: [VolumeKeyframe] = []


    enum CodingKeys: String, CodingKey { case id, mediaPath, sourceStart, sourceEnd, insertAt, speed, volume, kind, volumeKeyframes }

    init(id: UUID = UUID(), mediaPath: String, sourceStart: Double, sourceEnd: Double, insertAt: Double, speed: Double = 1, volume: Double = 1, kind: AudioSegmentKind = .music, volumeKeyframes: [VolumeKeyframe] = []) {
        self.id = id
        self.mediaPath = mediaPath
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.insertAt = insertAt
        self.speed = speed
        self.volume = volume
        self.kind = kind
        self.volumeKeyframes = volumeKeyframes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        mediaPath = try container.decode(String.self, forKey: .mediaPath)
        sourceStart = try container.decodeIfPresent(Double.self, forKey: .sourceStart) ?? 0
        sourceEnd = try container.decodeIfPresent(Double.self, forKey: .sourceEnd) ?? 0
        insertAt = try container.decodeIfPresent(Double.self, forKey: .insertAt) ?? 0
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        kind = try container.decodeIfPresent(AudioSegmentKind.self, forKey: .kind) ?? .music
        volumeKeyframes = try container.decodeIfPresent([VolumeKeyframe].self, forKey: .volumeKeyframes) ?? []
    }
}

struct TranscriptWord: Identifiable, Codable, Hashable {
    var id = UUID()
    var word: String
    var start: Double
    var end: Double
    var confidence: Double = 1
}

struct NormalizedPoint: Codable, Hashable {
    var x: Double
    var y: Double

    enum CodingKeys: String, CodingKey { case x, y }

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
    }
}

enum InteractionEventType: String, Codable, Hashable {
    case mouseMove
    case mouseDown
    case mouseUp
    case click
    case scroll
    case keyDown
    case hover
    case marker
    case drawPen
    case drawRectangle
    case drawArrow
    case drawPrivacy
    case drawSpotlight
    case drawText
    case drawClear
    case drawUndo
}

struct SemanticUIElement: Codable, Hashable {
    var role: String
    var title: String = ""
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var centerX: Double { x + width / 2 }
    var centerY: Double { y + height / 2 }

    enum CodingKeys: String, CodingKey { case role, title, x, y, width, height }

    init(role: String, title: String = "", x: Double, y: Double, width: Double, height: Double) {
        self.role = role
        self.title = title
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? "AXUnknown"
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Double.self, forKey: .height) ?? 0
    }
}

struct InteractionEvent: Identifiable, Codable, Hashable {
    var id = UUID()
    var time: Double
    var type: InteractionEventType
    var x: Double = 0.5
    var y: Double = 0.5
    var keys: String?
    var deltaX: Double = 0
    var deltaY: Double = 0
    var endX: Double = 0.5
    var endY: Double = 0.5
    var points: [NormalizedPoint] = []
    var strength: Double = 1
    var uiElement: SemanticUIElement?


    enum CodingKeys: String, CodingKey { case id, time, type, x, y, keys, deltaX, deltaY, endX, endY, points, strength, uiElement }

    init(id: UUID = UUID(), time: Double, type: InteractionEventType, x: Double = 0.5, y: Double = 0.5, keys: String? = nil, deltaX: Double = 0, deltaY: Double = 0, endX: Double = 0.5, endY: Double = 0.5, points: [NormalizedPoint] = [], strength: Double = 1, uiElement: SemanticUIElement? = nil) {
        self.id = id
        self.time = time
        self.type = type
        self.x = x
        self.y = y
        self.keys = keys
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.endX = endX
        self.endY = endY
        self.points = points
        self.strength = strength
        self.uiElement = uiElement
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        time = try container.decodeIfPresent(Double.self, forKey: .time) ?? 0
        type = try container.decodeIfPresent(InteractionEventType.self, forKey: .type) ?? .mouseMove
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        keys = try container.decodeIfPresent(String.self, forKey: .keys)
        deltaX = try container.decodeIfPresent(Double.self, forKey: .deltaX) ?? 0
        deltaY = try container.decodeIfPresent(Double.self, forKey: .deltaY) ?? 0
        endX = try container.decodeIfPresent(Double.self, forKey: .endX) ?? 0.5
        endY = try container.decodeIfPresent(Double.self, forKey: .endY) ?? 0.5
        points = try container.decodeIfPresent([NormalizedPoint].self, forKey: .points) ?? []
        strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 1
        uiElement = try container.decodeIfPresent(SemanticUIElement.self, forKey: .uiElement)
    }
}

struct ScreenTextMatch: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var time: Double
    var text: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct ProjectSettings: Codable, Hashable {
    var backgroundHex: String = "#000000"
    var backgroundGradientHex: String = "#000000"
    var backgroundStyle: BackgroundRenderStyle = .solid
    var backgroundImagePath: String?
    var deviceFrame: DeviceFrameStyle = .none
    var deviceFrameRotation: Double = 0
    var deviceFrameYaw: Double = 0
    var deviceFramePitch: Double = 0
    var deviceFrameMotion: String = "none"
    var deviceFrameMotionAmount: Double = 0.45
    var deviceFrameMotionSpeed: Double = 0.35
    var padding: Double = 64
    var cornerRadius: Double = 42
    var shadow: Double = 0
    var microphoneEnabled: Bool = true
    var microphoneDeviceID: String = ""
    var cameraDeviceID: String = ""
    var cameraEnabled: Bool = false
    var cameraDelay: Double = 0
    var systemAudioEnabled: Bool = true
    var recordingMode: RecordingCaptureMode = .display
    var recordingDisplayID: UInt32 = 0
    var recordingWindowID: UInt32 = 0
    var recordingAreaX: Double = 0
    var recordingAreaY: Double = 0
    var recordingAreaWidth: Double = 1
    var recordingAreaHeight: Double = 1
    var speakerNotes: String = ""
    var speakerNotesShown: Bool = true
    var recordingControlsShown: Bool = true
    var recordingAreaCoverShown: Bool = true
    var recordingCountdownSeconds: Int = 3
    var recordingFrameRate: Double = 60
    var recordingResolutionScale: Double = 1
    var recordingCodec: String = "h264"
    var recordingQuality: Double = 0.85
    var recordingDurationLimit: Double = 0
    var pushToTalkEnabled: Bool = false
    var pushToTalkKeyCode: Double = 61
    var semanticUIElementCaptureEnabled: Bool = true
    var autoZoomSensitivity: Double = 0.5
    var autoZoomPreferredScale: Double = 1.8
    var colorLUTPath: String?
    var hideDesktopContent: Bool = false
    var hideAppWhileRecording: Bool = true
    var cursorEnabled: Bool = true
    var cursorSmoothing: Bool = true
    var cursorScale: Double = 1.35
    var cursorSmoothingAmount: Double = 0.7
    var cursorHideWhenIdle: Bool = true
    var cursorIdleDelay: Double = 2.5
    var cursorTiltWithMotion: Bool = true
    var cursorCustomImagePath: String = ""
    var cursorHotspotX: Double = 0.12
    var cursorHotspotY: Double = 0.12
    var cursorEmphasis: String = "none"
    var cursorEmphasisRadius: Double = 0.11
    var cursorEmphasisDim: Double = 0.38
    var cursorEmphasisColorHex: String = "#FFFFFF"
    var clickEffects: Bool = true
    var clickEffectStyle: String = "ripple"
    var clickEffectColorHex: String = "#FFFFFF"
    var clickSoundsEnabled: Bool = false
    var clickSoundStyle: String = "soft"
    var clickSoundCustomPath: String = ""
    var clickSoundVolume: Double = 0.8
    var keyboardOverlayEnabled: Bool = true
    var enhanceAudio: Bool = false
    var audioLoudnessNormalizationEnabled: Bool = false
    var audioLoudnessTargetLUFS: Double = -14
    var audioNoiseReductionStrength: Double = 0
    var audioDuckingEnabled: Bool = false
    var audioDuckingLevel: Double = 0.22
    var audioDuckingAttack: Double = 0.12
    var audioDuckingRelease: Double = 0.45
    var audioDuckingHold: Double = 0.12
    var pauseTighteningThresholdDB: Double = -38
    var pauseTighteningMinimumDuration: Double = 0.65
    var pauseTighteningPadding: Double = 0.16
    var motionBlur: Bool = true
    var captionsEnabled: Bool = false
    var clipTransitionStyle: String = "cut"
    var clipTransitionDuration: Double = 0.35
    var exportWidth: Double = 0
    var exportHeight: Double = 0
    var exportFrameRate: Double = 60
    var exportCodec: String = "h264"
    var exportEncoder: String = "automatic"
    var exportQuality: String = "high"
    var exportAspectRatio: String = "source"
    var exportSmartVerticalReframe: Bool = true
    var exportResolution: String = "source"
    var exportBitrateMbps: Double = 0
    var exportAudioBitrateKbps: Double = 192
    var exportKeyframeSeconds: Double = 2
    var exportHardwareAcceleration: Bool = true
    var exportGIFLoop: Bool = true
    var exportChaptersEnabled: Bool = true
    var exportPreset: String = "studio-1080p"
    var visualPreset: String = "studio-dark"

    enum CodingKeys: String, CodingKey {
        case backgroundHex, backgroundGradientHex, backgroundStyle, backgroundImagePath, deviceFrame, deviceFrameRotation, deviceFrameYaw, deviceFramePitch, deviceFrameMotion, deviceFrameMotionAmount, deviceFrameMotionSpeed, padding, cornerRadius, shadow
        case microphoneEnabled, microphoneDeviceID, cameraDeviceID, cameraEnabled, cameraDelay, systemAudioEnabled, recordingMode, recordingDisplayID, recordingWindowID
        case recordingAreaX, recordingAreaY, recordingAreaWidth, recordingAreaHeight, speakerNotes, speakerNotesShown, recordingControlsShown, recordingAreaCoverShown, recordingCountdownSeconds, recordingFrameRate, recordingResolutionScale, recordingCodec, recordingQuality, recordingDurationLimit, pushToTalkEnabled, pushToTalkKeyCode, semanticUIElementCaptureEnabled, autoZoomSensitivity, autoZoomPreferredScale, colorLUTPath, hideDesktopContent, hideAppWhileRecording
        case cursorEnabled, cursorSmoothing, cursorScale, cursorSmoothingAmount, cursorHideWhenIdle, cursorIdleDelay, cursorTiltWithMotion, cursorCustomImagePath, cursorHotspotX, cursorHotspotY, cursorEmphasis, cursorEmphasisRadius, cursorEmphasisDim, cursorEmphasisColorHex, clickEffects, clickEffectStyle, clickEffectColorHex, clickSoundsEnabled, clickSoundStyle, clickSoundCustomPath, clickSoundVolume, keyboardOverlayEnabled, enhanceAudio, audioLoudnessNormalizationEnabled, audioLoudnessTargetLUFS, audioNoiseReductionStrength, audioDuckingEnabled, audioDuckingLevel, audioDuckingAttack, audioDuckingRelease, audioDuckingHold, pauseTighteningThresholdDB, pauseTighteningMinimumDuration, pauseTighteningPadding, motionBlur, captionsEnabled, clipTransitionStyle, clipTransitionDuration
        case exportWidth, exportHeight, exportFrameRate, exportCodec, exportEncoder, exportQuality, exportAspectRatio, exportSmartVerticalReframe, exportResolution, exportBitrateMbps, exportAudioBitrateKbps, exportKeyframeSeconds, exportHardwareAcceleration, exportGIFLoop, exportChaptersEnabled, exportPreset, visualPreset
    }

    init() {
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backgroundHex = try container.decodeIfPresent(String.self, forKey: .backgroundHex) ?? "#000000"
        backgroundGradientHex = try container.decodeIfPresent(String.self, forKey: .backgroundGradientHex) ?? "#000000"
        backgroundStyle = try container.decodeIfPresent(BackgroundRenderStyle.self, forKey: .backgroundStyle) ?? .solid
        backgroundImagePath = try container.decodeIfPresent(String.self, forKey: .backgroundImagePath)
        deviceFrame = try container.decodeIfPresent(DeviceFrameStyle.self, forKey: .deviceFrame) ?? .none
        deviceFrameRotation = try container.decodeIfPresent(Double.self, forKey: .deviceFrameRotation) ?? 0
        deviceFrameYaw = try container.decodeIfPresent(Double.self, forKey: .deviceFrameYaw) ?? 0
        deviceFramePitch = try container.decodeIfPresent(Double.self, forKey: .deviceFramePitch) ?? 0
        deviceFrameMotion = try container.decodeIfPresent(String.self, forKey: .deviceFrameMotion) ?? "none"
        deviceFrameMotionAmount = try container.decodeIfPresent(Double.self, forKey: .deviceFrameMotionAmount) ?? 0.45
        deviceFrameMotionSpeed = try container.decodeIfPresent(Double.self, forKey: .deviceFrameMotionSpeed) ?? 0.35
        padding = try container.decodeIfPresent(Double.self, forKey: .padding) ?? 64
        cornerRadius = try container.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 42
        shadow = try container.decodeIfPresent(Double.self, forKey: .shadow) ?? 0
        microphoneEnabled = try container.decodeIfPresent(Bool.self, forKey: .microphoneEnabled) ?? true
        microphoneDeviceID = try container.decodeIfPresent(String.self, forKey: .microphoneDeviceID) ?? ""
        cameraDeviceID = try container.decodeIfPresent(String.self, forKey: .cameraDeviceID) ?? ""
        cameraEnabled = try container.decodeIfPresent(Bool.self, forKey: .cameraEnabled) ?? false
        cameraDelay = try container.decodeIfPresent(Double.self, forKey: .cameraDelay) ?? 0
        systemAudioEnabled = try container.decodeIfPresent(Bool.self, forKey: .systemAudioEnabled) ?? true
        recordingMode = try container.decodeIfPresent(RecordingCaptureMode.self, forKey: .recordingMode) ?? .display
        recordingDisplayID = try container.decodeIfPresent(UInt32.self, forKey: .recordingDisplayID) ?? 0
        recordingWindowID = try container.decodeIfPresent(UInt32.self, forKey: .recordingWindowID) ?? 0
        recordingAreaX = try container.decodeIfPresent(Double.self, forKey: .recordingAreaX) ?? 0
        recordingAreaY = try container.decodeIfPresent(Double.self, forKey: .recordingAreaY) ?? 0
        recordingAreaWidth = try container.decodeIfPresent(Double.self, forKey: .recordingAreaWidth) ?? 1
        recordingAreaHeight = try container.decodeIfPresent(Double.self, forKey: .recordingAreaHeight) ?? 1
        speakerNotes = try container.decodeIfPresent(String.self, forKey: .speakerNotes) ?? ""
        speakerNotesShown = try container.decodeIfPresent(Bool.self, forKey: .speakerNotesShown) ?? true
        recordingControlsShown = try container.decodeIfPresent(Bool.self, forKey: .recordingControlsShown) ?? true
        recordingAreaCoverShown = try container.decodeIfPresent(Bool.self, forKey: .recordingAreaCoverShown) ?? true
        recordingCountdownSeconds = try container.decodeIfPresent(Int.self, forKey: .recordingCountdownSeconds) ?? 3
        recordingFrameRate = try container.decodeIfPresent(Double.self, forKey: .recordingFrameRate) ?? 60
        recordingResolutionScale = try container.decodeIfPresent(Double.self, forKey: .recordingResolutionScale) ?? 1
        recordingCodec = try container.decodeIfPresent(String.self, forKey: .recordingCodec) ?? "h264"
        recordingQuality = try container.decodeIfPresent(Double.self, forKey: .recordingQuality) ?? 0.85
        recordingDurationLimit = try container.decodeIfPresent(Double.self, forKey: .recordingDurationLimit) ?? 0
        pushToTalkEnabled = try container.decodeIfPresent(Bool.self, forKey: .pushToTalkEnabled) ?? false
        pushToTalkKeyCode = try container.decodeIfPresent(Double.self, forKey: .pushToTalkKeyCode) ?? 61
        semanticUIElementCaptureEnabled = try container.decodeIfPresent(Bool.self, forKey: .semanticUIElementCaptureEnabled) ?? true
        autoZoomSensitivity = try container.decodeIfPresent(Double.self, forKey: .autoZoomSensitivity) ?? 0.5
        autoZoomPreferredScale = try container.decodeIfPresent(Double.self, forKey: .autoZoomPreferredScale) ?? 1.8
        colorLUTPath = try container.decodeIfPresent(String.self, forKey: .colorLUTPath)
        hideDesktopContent = try container.decodeIfPresent(Bool.self, forKey: .hideDesktopContent) ?? false
        hideAppWhileRecording = try container.decodeIfPresent(Bool.self, forKey: .hideAppWhileRecording) ?? true
        cursorEnabled = try container.decodeIfPresent(Bool.self, forKey: .cursorEnabled) ?? true
        cursorSmoothing = try container.decodeIfPresent(Bool.self, forKey: .cursorSmoothing) ?? true
        cursorScale = try container.decodeIfPresent(Double.self, forKey: .cursorScale) ?? 1.35
        cursorSmoothingAmount = try container.decodeIfPresent(Double.self, forKey: .cursorSmoothingAmount) ?? 0.7
        cursorHideWhenIdle = try container.decodeIfPresent(Bool.self, forKey: .cursorHideWhenIdle) ?? true
        cursorIdleDelay = try container.decodeIfPresent(Double.self, forKey: .cursorIdleDelay) ?? 2.5
        cursorTiltWithMotion = try container.decodeIfPresent(Bool.self, forKey: .cursorTiltWithMotion) ?? true
        cursorCustomImagePath = try container.decodeIfPresent(String.self, forKey: .cursorCustomImagePath) ?? ""
        cursorHotspotX = try container.decodeIfPresent(Double.self, forKey: .cursorHotspotX) ?? 0.12
        cursorHotspotY = try container.decodeIfPresent(Double.self, forKey: .cursorHotspotY) ?? 0.12
        cursorEmphasis = try container.decodeIfPresent(String.self, forKey: .cursorEmphasis) ?? "none"
        cursorEmphasisRadius = try container.decodeIfPresent(Double.self, forKey: .cursorEmphasisRadius) ?? 0.11
        cursorEmphasisDim = try container.decodeIfPresent(Double.self, forKey: .cursorEmphasisDim) ?? 0.38
        cursorEmphasisColorHex = try container.decodeIfPresent(String.self, forKey: .cursorEmphasisColorHex) ?? "#FFFFFF"
        clickEffects = try container.decodeIfPresent(Bool.self, forKey: .clickEffects) ?? true
        clickEffectStyle = try container.decodeIfPresent(String.self, forKey: .clickEffectStyle) ?? "ripple"
        clickEffectColorHex = try container.decodeIfPresent(String.self, forKey: .clickEffectColorHex) ?? "#FFFFFF"
        clickSoundsEnabled = try container.decodeIfPresent(Bool.self, forKey: .clickSoundsEnabled) ?? false
        clickSoundStyle = try container.decodeIfPresent(String.self, forKey: .clickSoundStyle) ?? "soft"
        clickSoundCustomPath = try container.decodeIfPresent(String.self, forKey: .clickSoundCustomPath) ?? ""
        clickSoundVolume = try container.decodeIfPresent(Double.self, forKey: .clickSoundVolume) ?? 0.8
        keyboardOverlayEnabled = try container.decodeIfPresent(Bool.self, forKey: .keyboardOverlayEnabled) ?? true
        enhanceAudio = try container.decodeIfPresent(Bool.self, forKey: .enhanceAudio) ?? false
        audioLoudnessNormalizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .audioLoudnessNormalizationEnabled) ?? false
        audioLoudnessTargetLUFS = try container.decodeIfPresent(Double.self, forKey: .audioLoudnessTargetLUFS) ?? -14
        audioNoiseReductionStrength = try container.decodeIfPresent(Double.self, forKey: .audioNoiseReductionStrength) ?? 0
        audioDuckingEnabled = try container.decodeIfPresent(Bool.self, forKey: .audioDuckingEnabled) ?? false
        audioDuckingLevel = try container.decodeIfPresent(Double.self, forKey: .audioDuckingLevel) ?? 0.22
        audioDuckingAttack = try container.decodeIfPresent(Double.self, forKey: .audioDuckingAttack) ?? 0.12
        audioDuckingRelease = try container.decodeIfPresent(Double.self, forKey: .audioDuckingRelease) ?? 0.45
        audioDuckingHold = try container.decodeIfPresent(Double.self, forKey: .audioDuckingHold) ?? 0.12
        pauseTighteningThresholdDB = try container.decodeIfPresent(Double.self, forKey: .pauseTighteningThresholdDB) ?? -38
        pauseTighteningMinimumDuration = try container.decodeIfPresent(Double.self, forKey: .pauseTighteningMinimumDuration) ?? 0.65
        pauseTighteningPadding = try container.decodeIfPresent(Double.self, forKey: .pauseTighteningPadding) ?? 0.16
        motionBlur = try container.decodeIfPresent(Bool.self, forKey: .motionBlur) ?? true
        captionsEnabled = try container.decodeIfPresent(Bool.self, forKey: .captionsEnabled) ?? false
        clipTransitionStyle = try container.decodeIfPresent(String.self, forKey: .clipTransitionStyle) ?? "cut"
        clipTransitionDuration = try container.decodeIfPresent(Double.self, forKey: .clipTransitionDuration) ?? 0.35
        exportWidth = try container.decodeIfPresent(Double.self, forKey: .exportWidth) ?? 0
        exportHeight = try container.decodeIfPresent(Double.self, forKey: .exportHeight) ?? 0
        exportFrameRate = try container.decodeIfPresent(Double.self, forKey: .exportFrameRate) ?? 60
        exportCodec = try container.decodeIfPresent(String.self, forKey: .exportCodec) ?? "h264"
        exportEncoder = try container.decodeIfPresent(String.self, forKey: .exportEncoder) ?? "automatic"
        exportQuality = try container.decodeIfPresent(String.self, forKey: .exportQuality) ?? "high"
        exportAspectRatio = try container.decodeIfPresent(String.self, forKey: .exportAspectRatio) ?? "source"
        exportSmartVerticalReframe = try container.decodeIfPresent(Bool.self, forKey: .exportSmartVerticalReframe) ?? true
        exportResolution = try container.decodeIfPresent(String.self, forKey: .exportResolution) ?? "source"
        exportBitrateMbps = try container.decodeIfPresent(Double.self, forKey: .exportBitrateMbps) ?? 0
        exportAudioBitrateKbps = try container.decodeIfPresent(Double.self, forKey: .exportAudioBitrateKbps) ?? 192
        exportKeyframeSeconds = try container.decodeIfPresent(Double.self, forKey: .exportKeyframeSeconds) ?? 2
        exportHardwareAcceleration = try container.decodeIfPresent(Bool.self, forKey: .exportHardwareAcceleration) ?? true
        exportGIFLoop = try container.decodeIfPresent(Bool.self, forKey: .exportGIFLoop) ?? true
        exportChaptersEnabled = try container.decodeIfPresent(Bool.self, forKey: .exportChaptersEnabled) ?? true
        exportPreset = try container.decodeIfPresent(String.self, forKey: .exportPreset) ?? "studio-1080p"
        visualPreset = try container.decodeIfPresent(String.self, forKey: .visualPreset) ?? "studio-dark"
    }
}


extension ProjectSettings {
    /// Applies a complete, original visual look in one action.
    ///
    /// The presets are intentionally more than background swatches: commercial
    /// screen-recording products make their strongest first impression through
    /// coordinated canvas, device, cursor, click and transition choices. This
    /// method first resets the preset-owned subset to deterministic defaults so
    /// switching between looks does not inherit stale styling, then applies the
    /// selected look. Content-oriented settings such as captions, transcript,
    /// masks, zooms and export dimensions are deliberately untouched.
    mutating func applyVisualPresetLook(_ preset: String) {
        visualPreset = preset
        backgroundImagePath = nil
        deviceFrameRotation = 0
        deviceFrameYaw = 0
        deviceFramePitch = 0
        deviceFrameMotion = "none"
        deviceFrameMotionAmount = 0.45
        deviceFrameMotionSpeed = 0.35
        cursorScale = 1.5
        cursorEmphasis = "none"
        cursorEmphasisRadius = 0.11
        cursorEmphasisDim = 0.38
        cursorEmphasisColorHex = "#FFFFFF"
        clickEffectStyle = "ripple"
        clickEffectColorHex = "#FFFFFF"
        clickSoundsEnabled = false
        clickSoundStyle = "soft"
        clickSoundVolume = 0.8
        clipTransitionStyle = "cut"
        clipTransitionDuration = 0.35

        switch preset {
        case "clean-light":
            backgroundHex = "#F4F1EA"
            backgroundGradientHex = "#C9D7F2"
            backgroundStyle = .gradient
            deviceFrame = .browser
            padding = 86
            cornerRadius = 18
            shadow = 0.24
            cursorScale = 1.3
            clickEffectColorHex = "#3D5AFE"
        case "social-bold":
            backgroundHex = "#21002E"
            backgroundGradientHex = "#FF3D68"
            backgroundStyle = .mesh
            deviceFrame = .none
            padding = 110
            cornerRadius = 42
            shadow = 0.5
            cursorScale = 1.7
            clickEffectStyle = "double"
            clickEffectColorHex = "#FF8BCB"
            clipTransitionStyle = "flash"
            clipTransitionDuration = 0.28
        case "minimal":
            backgroundHex = "#0B0B0D"
            backgroundGradientHex = "#0B0B0D"
            backgroundStyle = .solid
            deviceFrame = .none
            padding = 42
            cornerRadius = 8
            shadow = 0
            cursorScale = 1.18
        case "presentation":
            backgroundHex = "#061522"
            backgroundGradientHex = "#123D63"
            backgroundStyle = .ocean
            deviceFrame = .macBook
            padding = 96
            cornerRadius = 24
            shadow = 0.4
            deviceFrameRotation = -6
            deviceFrameYaw = 0.32
            deviceFramePitch = 0.12
            deviceFrameMotion = "float"
            deviceFrameMotionAmount = 0.28
            deviceFrameMotionSpeed = 0.24
            cursorScale = 1.42
            clipTransitionStyle = "fade"
            clipTransitionDuration = 0.32
        case "warm-sunset":
            backgroundHex = "#2A0E24"
            backgroundGradientHex = "#D9506A"
            backgroundStyle = .sunset
            deviceFrame = .none
            padding = 82
            cornerRadius = 34
            shadow = 0.38
            cursorScale = 1.45
            clickEffectColorHex = "#FFB86B"
            clickEffectStyle = "glow"
        case "paper-docs":
            backgroundHex = "#F7F3E8"
            backgroundGradientHex = "#D8CBB1"
            backgroundStyle = .paper
            deviceFrame = .browser
            padding = 92
            cornerRadius = 16
            shadow = 0.2
            cursorScale = 1.24
            clickEffectColorHex = "#7A5A2D"
        case "neon-launch":
            backgroundHex = "#020617"
            backgroundGradientHex = "#00E5FF"
            backgroundStyle = .neon
            deviceFrame = .none
            padding = 118
            cornerRadius = 44
            shadow = 0.55
            cursorScale = 1.72
            cursorEmphasis = "halo"
            cursorEmphasisColorHex = "#00E5FF"
            cursorEmphasisDim = 0.28
            clickEffectStyle = "burst"
            clickEffectColorHex = "#7DF9FF"
            clickSoundsEnabled = true
            clickSoundStyle = "pop"
            clipTransitionStyle = "flash"
            clipTransitionDuration = 0.24
        case "forest-webinar":
            backgroundHex = "#071A12"
            backgroundGradientHex = "#315C3E"
            backgroundStyle = .forest
            deviceFrame = .macBook
            padding = 104
            cornerRadius = 20
            shadow = 0.32
            deviceFrameMotion = "float"
            deviceFrameMotionAmount = 0.16
            deviceFrameMotionSpeed = 0.18
            cursorScale = 1.35
            clickEffectColorHex = "#B7E4A7"
            clipTransitionStyle = "fade"
            clipTransitionDuration = 0.36
        case "mono-minimal":
            backgroundHex = "#101010"
            backgroundGradientHex = "#3B3B3B"
            backgroundStyle = .monochrome
            deviceFrame = .browser
            padding = 54
            cornerRadius = 8
            shadow = 0.08
            cursorScale = 1.16
            cursorEmphasis = "spotlight"
            cursorEmphasisDim = 0.24
            clickEffectColorHex = "#FFFFFF"
        case "waves-creator":
            backgroundHex = "#071A33"
            backgroundGradientHex = "#4B7BFF"
            backgroundStyle = .waves
            deviceFrame = .none
            padding = 126
            cornerRadius = 48
            shadow = 0.45
            cursorScale = 1.75
            cursorEmphasis = "halo"
            cursorEmphasisColorHex = "#7DDCFF"
            cursorEmphasisDim = 0.22
            clickEffectStyle = "ring"
            clickEffectColorHex = "#8AD7FF"
            clickSoundsEnabled = true
            clickSoundStyle = "tick"
            clipTransitionStyle = "flash"
            clipTransitionDuration = 0.3
        case "orbit-launch":
            backgroundHex = "#111318"
            backgroundGradientHex = "#3D465A"
            backgroundStyle = .studio
            deviceFrame = .macBook
            padding = 92
            cornerRadius = 24
            shadow = 0.42
            deviceFrameRotation = -4
            deviceFrameYaw = 0.24
            deviceFramePitch = 0.1
            deviceFrameMotion = "orbit"
            deviceFrameMotionAmount = 0.42
            deviceFrameMotionSpeed = 0.28
            cursorScale = 1.5
            clickEffectStyle = "pulse"
            clickEffectColorHex = "#9AAEFF"
            clipTransitionStyle = "blur"
            clipTransitionDuration = 0.4
        default:
            // Studio dark is the Amulet look: a genuinely black canvas rather
            // than the blue-purple gradient normally associated with editors.
            // Keeping the established identifier preserves existing projects.
            visualPreset = "studio-dark"
            backgroundHex = "#000000"
            backgroundGradientHex = "#000000"
            backgroundStyle = .solid
            deviceFrame = .none
            padding = 64
            cornerRadius = 42
            shadow = 0
            cursorScale = 1.35
            clickEffectColorHex = "#FFFFFF"
        }
    }
}

struct ProjectDocument: Codable, Hashable {
    var version: Int = 2
    var mediaPath: String?
    var trimStart: Double?
    var trimEnd: Double?
    var clips: [TimelineClip]
    var zooms: [ZoomSegment]
    var cameraLayouts: [CameraLayout]
    var masks: [MaskSegment]
    var captions: [CaptionSegment]
    var titleCards: [TitleCardSegment]
    var annotations: [AnnotationSegment]
    var shortcuts: [ShortcutOverlay]
    var cursorSegments: [CursorSegment]
    var audioSegments: [AudioSegment]
    var transcript: [TranscriptWord]
    var interactionEvents: [InteractionEvent]
    var settings: ProjectSettings

    init(
        version: Int = 2,
        mediaPath: String? = nil,
        trimStart: Double? = nil,
        trimEnd: Double? = nil,
        clips: [TimelineClip] = [],
        zooms: [ZoomSegment] = [],
        cameraLayouts: [CameraLayout] = [],
        masks: [MaskSegment] = [],
        captions: [CaptionSegment] = [],
        titleCards: [TitleCardSegment] = [],
        annotations: [AnnotationSegment] = [],
        shortcuts: [ShortcutOverlay] = [],
        cursorSegments: [CursorSegment] = [],
        audioSegments: [AudioSegment] = [],
        transcript: [TranscriptWord] = [],
        interactionEvents: [InteractionEvent] = [],
        settings: ProjectSettings = ProjectSettings()
    ) {
        self.version = version
        self.mediaPath = mediaPath
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.clips = clips
        self.zooms = zooms
        self.cameraLayouts = cameraLayouts
        self.masks = masks
        self.captions = captions
        self.titleCards = titleCards
        self.annotations = annotations
        self.shortcuts = shortcuts
        self.cursorSegments = cursorSegments
        self.audioSegments = audioSegments
        self.transcript = transcript
        self.interactionEvents = interactionEvents
        self.settings = settings
    }


    /// Remaps playback-timed overlays through a change in clip overlap while
    /// preserving their attachment to the underlying source media. Cursor and
    /// transcript data do not need this pass because they are already stored in
    /// source time; zooms/captions/cards/audio insertion points are timeline-time
    /// user data and would otherwise drift whenever a ripple-style crossfade
    /// shortened or lengthened the program.
    mutating func remapPlaybackTimedElements(from oldClips: [TimelineClip]) {
        // Reordering is a valid timing edit too: clip identity is stable even
        // though positions in the array change. Compare identity as a multiset
        // and then compare ranges by clip ID rather than positional zip so
        // zooms/captions/callouts remain attached to their source scene.
        guard oldClips.count == clips.count,
              Set(oldClips.map(\.id)) == Set(clips.map(\.id)) else { return }
        let newClips = clips
        let oldDuration = max(0.001, TimelineMapper.duration(for: oldClips))
        let newDuration = max(0.001, TimelineMapper.duration(for: newClips))
        let oldRanges = TimelineMapper.ranges(for: oldClips)
        let newRanges = TimelineMapper.ranges(for: newClips)
        let newRangesByID = Dictionary(uniqueKeysWithValues: newRanges.map { ($0.clip.id, $0) })
        let timingChanged = oldRanges.contains { oldRange in
            guard let newRange = newRangesByID[oldRange.clip.id] else { return true }
            return abs(oldRange.start - newRange.start) > 0.001 || abs(oldRange.end - newRange.end) > 0.001
        }
        guard timingChanged else { return }

        func mapNormally(_ time: Double) -> Double {
            guard time.isFinite, time >= 0 else { return max(0, time) }
            // Zero is meaningful timeline content too: when the first clip is
            // reordered, overlays beginning at zero must travel with that clip
            // rather than being pinned to the new program start.
            // Overlaps are inherently ambiguous: two source clips are visible at
            // once. For overlay ripple-mapping we deliberately prefer the later/
            // incoming clip throughout the overlap. That keeps callouts authored
            // after a cut attached to the following scene on both application and
            // removal; the visually dominant outgoing side remains available to
            // normal editing through TimelineMapper.sourceTime's weight-based pick.
            let states = TimelineMapper.transitionStates(at: time, in: oldClips)
            let state = states.count > 1 ? states.last : states.max(by: { $0.weight < $1.weight })
            if let state,
               let mapped = TimelineMapper.playbackTime(forSourceTime: state.clip.sourceStart + max(0, time - state.start) * state.clip.speed, clipID: state.clip.id, in: newClips) {
                return max(0, mapped)
            }
            if let source = TimelineMapper.sourceTime(at: time, in: oldClips),
               let mapped = TimelineMapper.playbackTime(forSourceTime: source.sourceTime, clipID: source.clip.id, in: newClips) {
                return max(0, mapped)
            }
            return max(0, time + (newDuration - oldDuration))
        }

        func mappedTime(_ time: Double, preferPrecedingClip: Bool = false) -> Double {
            // Half-open hard-cut ownership is correct for playback, but an
            // overlay endpoint exactly on a cut is usually the *end* of content
            // belonging to the outgoing scene. Probe just before that boundary
            // and compensate for the probe distance so a clip-covering overlay
            // keeps its duration after reorder instead of collapsing to zero.
            if preferPrecedingClip, time > 0 {
                let boundaryStates = TimelineMapper.transitionStates(at: time, in: oldClips)
                if boundaryStates.count == 1,
                   let boundaryState = boundaryStates.first,
                   abs(boundaryState.start - time) < 0.000001 {
                    let epsilon = min(0.001, max(0.00001, boundaryState.clip.playbackDuration / 1000))
                    let probeTime = max(0, time - epsilon)
                    if let probeSource = TimelineMapper.sourceTime(at: probeTime, in: oldClips) {
                        return max(0, mapNormally(probeTime) + epsilon / max(0.01, probeSource.clip.speed))
                    }
                }
            }
            return mapNormally(time)
        }

        func mappedRange(_ start: Double, _ end: Double) -> (start: Double, end: Double) {
            let first = mappedTime(start)
            let second = mappedTime(end, preferPrecedingClip: end > start)
            return (min(first, second), max(first, second))
        }

        for index in zooms.indices {
            let mapped = mappedRange(zooms[index].start, zooms[index].end)
            zooms[index].start = mapped.start
            zooms[index].end = mapped.end
        }
        for index in cameraLayouts.indices {
            let mapped = mappedRange(cameraLayouts[index].start, cameraLayouts[index].end)
            cameraLayouts[index].start = mapped.start
            cameraLayouts[index].end = mapped.end
        }
        for index in masks.indices {
            let mapped = mappedRange(masks[index].start, masks[index].end)
            masks[index].start = mapped.start
            masks[index].end = mapped.end
        }
        for index in captions.indices {
            let mapped = mappedRange(captions[index].start, captions[index].end)
            captions[index].start = mapped.start
            captions[index].end = mapped.end
        }
        for index in titleCards.indices {
            let mapped = mappedRange(titleCards[index].start, titleCards[index].end)
            titleCards[index].start = mapped.start
            titleCards[index].end = mapped.end
        }
        for index in annotations.indices {
            let mapped = mappedRange(annotations[index].start, annotations[index].end)
            annotations[index].start = mapped.start
            annotations[index].end = mapped.end
        }
        for index in shortcuts.indices {
            let mapped = mappedRange(shortcuts[index].start, shortcuts[index].end)
            shortcuts[index].start = mapped.start
            shortcuts[index].end = mapped.end
        }
        for index in cursorSegments.indices {
            let mapped = mappedRange(cursorSegments[index].start, cursorSegments[index].end)
            cursorSegments[index].start = mapped.start
            cursorSegments[index].end = mapped.end
        }
        for index in audioSegments.indices {
            audioSegments[index].insertAt = mappedTime(audioSegments[index].insertAt)
        }
    }

    /// Duplicates a clip immediately after itself and ripples timeline-time
    /// user data after the insertion point. This lives on the document rather
    /// than in the SwiftUI state object so interactive editing and MCP automation
    /// cannot diverge in transition or overlay timing behavior.
    @discardableResult
    mutating func duplicateClip(at index: Int) -> UUID? {
        guard clips.indices.contains(index) else { return nil }
        let oldClips = clips
        let oldDuration = TimelineMapper.duration(for: oldClips)
        let insertionTime = TimelineMapper.ranges(for: oldClips)[index].end
        var duplicate = clips[index]
        duplicate.id = UUID()
        // The copied outgoing edge belongs after the duplicate. Clearing it on
        // the original prevents an unintended transition into its own copy.
        clips[index].overlapAfter = 0
        clips[index].transitionAfter = nil
        clips[index].transitionDurationAfter = nil
        clips.insert(duplicate, at: index + 1)
        shiftPlaybackTimedElements(after: insertionTime, by: TimelineMapper.duration(for: clips) - oldDuration)
        return duplicate.id
    }

    /// Ripple-removes a clip and the overlay time occupied exclusively by that
    /// clip. Later timeline-time user data moves earlier with the following
    /// scenes; ranges crossing the deletion boundary are shortened instead of
    /// being detached. Undo remains the escape hatch for intentionally removing
    /// overlays whose range lies entirely inside the deleted scene.
    @discardableResult
    mutating func removeClip(at index: Int) -> Bool {
        guard clips.indices.contains(index), clips.count > 1 else { return false }
        let oldClips = clips
        let oldDuration = TimelineMapper.duration(for: oldClips)
        let deletedRange = TimelineMapper.ranges(for: oldClips)[index]
        clips.remove(at: index)
        let delta = TimelineMapper.duration(for: clips) - oldDuration
        rippleDeletePlaybackTimedElements(from: deletedRange.start, to: deletedRange.end, by: delta)
        return true
    }

    private mutating func rippleDeletePlaybackTimedElements(from cutStart: Double, to cutEnd: Double, by delta: Double) {
        guard delta.isFinite, delta < -0.001, cutEnd > cutStart else { return }
        func mappedRange(_ start: Double, _ end: Double) -> (start: Double, end: Double)? {
            if end <= cutStart + 0.000001 { return (start, end) }
            if start >= cutEnd - 0.000001 {
                let shiftedStart = max(0, start + delta)
                return (shiftedStart, max(shiftedStart, end + delta))
            }
            if start < cutStart, end > cutEnd {
                let shiftedEnd = max(start, end + delta)
                guard shiftedEnd - start >= 0.01 else { return nil }
                return (start, shiftedEnd)
            }
            if start < cutStart {
                guard cutStart - start >= 0.01 else { return nil }
                return (start, cutStart)
            }
            if end > cutEnd {
                let shiftedStart = cutStart
                let shiftedEnd = max(shiftedStart, end + delta)
                guard shiftedEnd - shiftedStart >= 0.01 else { return nil }
                return (shiftedStart, shiftedEnd)
            }
            return nil
        }
        func mapRange<T>(in values: inout [T], _ read: (T) -> (Double, Double), _ write: (inout T, Double, Double) -> Void) {
            values = values.compactMap { original in
                let (start, end) = read(original)
                guard let mapped = mappedRange(start, end) else { return nil }
                var value = original
                write(&value, mapped.start, mapped.end)
                return value
            }
        }
        mapRange(in: &zooms, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &cameraLayouts, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &masks, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &captions, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &titleCards, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &annotations, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &shortcuts, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        mapRange(in: &cursorSegments, { ($0.start, $0.end) }, { value, start, end in value.start = start; value.end = end })
        for index in audioSegments.indices {
            if audioSegments[index].insertAt >= cutEnd {
                audioSegments[index].insertAt = max(0, audioSegments[index].insertAt + delta)
            } else if audioSegments[index].insertAt >= cutStart {
                audioSegments[index].insertAt = cutStart
            }
        }
    }

    /// Moves timeline-time overlay ranges after an insertion/removal boundary.
    /// Ranges crossing the boundary are extended or shortened rather than being
    /// detached from the underlying scene; transcript and interaction telemetry
    /// deliberately stay in source time and are not shifted here.
    mutating func shiftPlaybackTimedElements(after time: Double, by delta: Double) {
        guard delta.isFinite, abs(delta) > 0.001 else { return }
        func shiftedRange(_ start: Double, _ end: Double) -> (start: Double, end: Double) {
            let shiftedStart = start >= time ? max(0, start + delta) : start
            let shiftedEnd = end > time ? max(shiftedStart, end + delta) : end
            return (shiftedStart, max(shiftedStart, shiftedEnd))
        }
        for index in zooms.indices {
            let mapped = shiftedRange(zooms[index].start, zooms[index].end)
            zooms[index].start = mapped.start
            zooms[index].end = mapped.end
        }
        for index in cameraLayouts.indices {
            let mapped = shiftedRange(cameraLayouts[index].start, cameraLayouts[index].end)
            cameraLayouts[index].start = mapped.start
            cameraLayouts[index].end = mapped.end
        }
        for index in masks.indices {
            let mapped = shiftedRange(masks[index].start, masks[index].end)
            masks[index].start = mapped.start
            masks[index].end = mapped.end
        }
        for index in captions.indices {
            let mapped = shiftedRange(captions[index].start, captions[index].end)
            captions[index].start = mapped.start
            captions[index].end = mapped.end
        }
        for index in titleCards.indices {
            let mapped = shiftedRange(titleCards[index].start, titleCards[index].end)
            titleCards[index].start = mapped.start
            titleCards[index].end = mapped.end
        }
        for index in annotations.indices {
            let mapped = shiftedRange(annotations[index].start, annotations[index].end)
            annotations[index].start = mapped.start
            annotations[index].end = mapped.end
        }
        for index in shortcuts.indices {
            let mapped = shiftedRange(shortcuts[index].start, shortcuts[index].end)
            shortcuts[index].start = mapped.start
            shortcuts[index].end = mapped.end
        }
        for index in cursorSegments.indices {
            let mapped = shiftedRange(cursorSegments[index].start, cursorSegments[index].end)
            cursorSegments[index].start = mapped.start
            cursorSegments[index].end = mapped.end
        }
        for index in audioSegments.indices where audioSegments[index].insertAt >= time {
            audioSegments[index].insertAt = max(0, audioSegments[index].insertAt + delta)
        }
    }

    enum CodingKeys: String, CodingKey {
        case version, mediaPath, trimStart, trimEnd, clips, zooms, cameraLayouts, masks, captions, titleCards, annotations, shortcuts, cursorSegments, audioSegments, transcript, interactionEvents, settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        mediaPath = try container.decodeIfPresent(String.self, forKey: .mediaPath)
        trimStart = try container.decodeIfPresent(Double.self, forKey: .trimStart)
        trimEnd = try container.decodeIfPresent(Double.self, forKey: .trimEnd)
        clips = try container.decodeIfPresent([TimelineClip].self, forKey: .clips) ?? []
        zooms = try container.decodeIfPresent([ZoomSegment].self, forKey: .zooms) ?? []
        cameraLayouts = try container.decodeIfPresent([CameraLayout].self, forKey: .cameraLayouts) ?? []
        masks = try container.decodeIfPresent([MaskSegment].self, forKey: .masks) ?? []
        captions = try container.decodeIfPresent([CaptionSegment].self, forKey: .captions) ?? []
        titleCards = try container.decodeIfPresent([TitleCardSegment].self, forKey: .titleCards) ?? []
        annotations = try container.decodeIfPresent([AnnotationSegment].self, forKey: .annotations) ?? []
        shortcuts = try container.decodeIfPresent([ShortcutOverlay].self, forKey: .shortcuts) ?? []
        cursorSegments = try container.decodeIfPresent([CursorSegment].self, forKey: .cursorSegments) ?? []
        audioSegments = try container.decodeIfPresent([AudioSegment].self, forKey: .audioSegments) ?? []
        transcript = try container.decodeIfPresent([TranscriptWord].self, forKey: .transcript) ?? []
        interactionEvents = try container.decodeIfPresent([InteractionEvent].self, forKey: .interactionEvents) ?? []
        settings = try container.decodeIfPresent(ProjectSettings.self, forKey: .settings) ?? ProjectSettings()

        if clips.isEmpty, let mediaPath {
            clips = [TimelineClip(mediaPath: mediaPath, sourceStart: trimStart ?? 0, sourceEnd: trimEnd ?? 0)]
        }
    }
}

struct ClipPlaybackRange: Hashable {
    var clip: TimelineClip
    var start: Double
    var end: Double
}

struct ClipTransitionState: Hashable {
    var clip: TimelineClip
    var start: Double
    var end: Double
    var weight: Double
}

enum TimelineMapper {
    /// Effective overlap between `clips[index]` and the following clip. The
    /// requested value is clamped to both clip durations so a malformed project
    /// cannot create negative-time ranges.
    static func overlap(after index: Int, in clips: [TimelineClip]) -> Double {
        guard clips.indices.contains(index), index + 1 < clips.count else { return 0 }
        let requested = max(0, clips[index].overlapAfter)
        guard requested > 0.001 else { return 0 }
        return min(requested, max(0, clips[index].playbackDuration), max(0, clips[index + 1].playbackDuration))
    }

    /// Effective transition style at the edge after a clip. Structural overlap
    /// always wins because simultaneous frames are already a true crossfade;
    /// otherwise an optional per-edge override beats the project-wide default.
    static func transitionStyle(after index: Int, in clips: [TimelineClip], settings: ProjectSettings) -> String {
        guard clips.indices.contains(index), index + 1 < clips.count else { return "cut" }
        if overlap(after: index, in: clips) > 0.001 { return "crossfade" }
        return (clips[index].transitionAfter ?? settings.clipTransitionStyle).lowercased()
    }

    static func transitionDuration(after index: Int, in clips: [TimelineClip], settings: ProjectSettings) -> Double {
        guard clips.indices.contains(index) else { return settings.clipTransitionDuration }
        if transitionStyle(after: index, in: clips, settings: settings) == "crossfade" {
            return overlap(after: index, in: clips)
        }
        return max(0.12, min(1.5, clips[index].transitionDurationAfter ?? settings.clipTransitionDuration))
    }

    static func ranges(for clips: [TimelineClip]) -> [ClipPlaybackRange] {
        var cursor = 0.0
        var output: [ClipPlaybackRange] = []
        output.reserveCapacity(clips.count)
        for (index, clip) in clips.enumerated() {
            let range = ClipPlaybackRange(clip: clip, start: cursor, end: cursor + clip.playbackDuration)
            output.append(range)
            cursor = max(0, range.end - overlap(after: index, in: clips))
        }
        return output
    }

    static func duration(for clips: [TimelineClip]) -> Double {
        ranges(for: clips).last?.end ?? 0
    }

    /// Returns every clip active at a playback instant with its crossfade
    /// visibility weight. In an overlap the outgoing clip linearly fades out
    /// while the incoming clip fades in; outside overlaps weights are simply 1.
    /// Keeping this calculation in the mapper prevents preview/export and
    /// editing operations from disagreeing about overlap-aware timeline time.
    static func transitionStates(at playbackTime: Double, in clips: [TimelineClip]) -> [ClipTransitionState] {
        let ranges = ranges(for: clips)
        var output: [ClipTransitionState] = []
        for (index, range) in ranges.enumerated() {
            // Treat ordinary ranges as half-open so a hard-cut instant belongs
            // to the incoming clip rather than blending two equal-weight frames
            // for one output sample. The final endpoint remains inclusive.
            let includesEnd = index == ranges.count - 1
            guard playbackTime >= range.start, playbackTime < range.end || (includesEnd && playbackTime <= range.end) else { continue }
            var weight = 1.0
            if index > 0 {
                let overlap = overlap(after: index - 1, in: clips)
                if overlap > 0.001, playbackTime >= range.start, playbackTime <= range.start + overlap {
                    weight = min(weight, max(0, min(1, (playbackTime - range.start) / overlap)))
                }
            }
            if index + 1 < ranges.count {
                let overlap = overlap(after: index, in: clips)
                let nextStart = ranges[index + 1].start
                if overlap > 0.001, playbackTime >= nextStart, playbackTime <= range.end {
                    weight = min(weight, max(0, min(1, (range.end - playbackTime) / overlap)))
                }
            }
            output.append(ClipTransitionState(clip: range.clip, start: range.start, end: range.end, weight: weight))
        }
        return output
    }

    static func sourceTime(at playbackTime: Double, in clips: [TimelineClip]) -> (clip: TimelineClip, sourceTime: Double)? {
        if let state = transitionStates(at: playbackTime, in: clips).max(by: { $0.weight < $1.weight }) {
            let clipTime = max(0, playbackTime - state.start)
            return (state.clip, state.clip.sourceStart + clipTime * state.clip.speed)
        }
        guard let last = clips.last, playbackTime >= 0 else { return nil }
        return (last, last.sourceEnd)
    }

    static func playbackTime(forSourceTime sourceTime: Double, clipID: UUID, in clips: [TimelineClip]) -> Double? {
        for range in ranges(for: clips) where range.clip.id == clipID {
            guard sourceTime >= range.clip.sourceStart && sourceTime <= range.clip.sourceEnd, range.clip.speed > 0 else { continue }
            return range.start + (sourceTime - range.clip.sourceStart) / range.clip.speed
        }
        return nil
    }

    static func playbackTime(forSourceTime sourceTime: Double, in clips: [TimelineClip]) -> Double? {
        for range in ranges(for: clips) {
            guard sourceTime >= range.clip.sourceStart && sourceTime <= range.clip.sourceEnd, range.clip.speed > 0 else { continue }
            return range.start + (sourceTime - range.clip.sourceStart) / range.clip.speed
        }
        return nil
    }
}

enum DeviceFrameStyle: String, Codable, Hashable, CaseIterable {
    case none
    case browser
    case macBook
    case iPhone
}

enum BackgroundRenderStyle: String, Codable, Hashable, CaseIterable {
    case gradient
    case solid
    case grid
    case aurora
    case sunset
    case ocean
    case mesh
    case studio
    case forest
    case neon
    case monochrome
    case paper
    case waves
}

enum RecordingCaptureMode: String, Codable, Hashable, CaseIterable {
    case display
    case window
    case area
}

struct CapturableDeviceInfo: Identifiable, Hashable {
    var id: String
    var name: String
    var mediaType: String
}

struct CapturableDisplayInfo: Identifiable, Hashable {
    var id: UInt32
    var name: String
    var width: Int
    var height: Int
}

struct CapturableWindowInfo: Identifiable, Hashable {
    var id: CGWindowID
    var title: String
    var ownerName: String
    var x: Double = 0
    var y: Double = 0
    var width: Double = 1
    var height: Double = 1
}

enum StudioError: LocalizedError {
    case noDisplay
    case noVideoTrack
    case exportFailed(String)
    case recorderFailed(String)
    case invalidProject(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No capture display is available."
        case .noVideoTrack: return "The selected file does not contain a video track."
        case .exportFailed(let message): return message
        case .recorderFailed(let message): return message
        case .invalidProject(let message): return message
        }
    }
}
