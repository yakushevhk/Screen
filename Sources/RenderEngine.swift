import Foundation
import AVFoundation
import CoreImage
import AppKit
import QuartzCore
import Vision

struct StudioRenderModel: Sendable {
    var outputSize: CGSize
    var duration: Double
    var videoRect: CGRect
    var naturalVideoSize: CGSize
    var screenTrackID: CMPersistentTrackID
    var cameraTrackID: CMPersistentTrackID?
    var zooms: [ZoomSegment]
    var cameraLayouts: [CameraLayout]
    var masks: [MaskSegment]
    var captions: [CaptionSegment]
    var titleCards: [TitleCardSegment]
    var annotations: [AnnotationSegment]
    var shortcuts: [ShortcutOverlay]
    var cursorSegments: [CursorSegment]
    var interactionEvents: [InteractionEvent]
    var clips: [TimelineClip]
    var settings: ProjectSettings
    var clipVideoTrackIDs: [UUID: CMPersistentTrackID] = [:]
    var clipCameraTrackIDs: [UUID: CMPersistentTrackID] = [:]
}

private final class RenderModelStore: @unchecked Sendable {
    static let shared = RenderModelStore()
    private let lock = NSLock()
    private var model: StudioRenderModel?

    func set(_ model: StudioRenderModel) {
        lock.lock()
        self.model = model
        lock.unlock()
    }

    func get() -> StudioRenderModel? {
        lock.lock()
        defer { lock.unlock() }
        return model
    }
}

func configureStudioRenderModel(_ model: StudioRenderModel) {
    RenderModelStore.shared.set(model)
}

final class StudioVideoCompositor: NSObject, AVVideoCompositing {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let eventCacheLock = NSLock()
    private var cachedPlaybackEvents: [InteractionEvent]?
    private var cachedPositionEvents: [InteractionEvent]?
    private let staticRenderLock = NSLock()
    private var staticRenderCache: [String: CIImage] = [:]

    var sourcePixelBufferAttributes: [String : Any]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]

    var requiredPixelBufferAttributesForRenderContext: [String : Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
    }

    private func playbackEvents(for model: StudioRenderModel) -> [InteractionEvent] {
        eventCacheLock.lock()
        if let cachedPlaybackEvents {
            eventCacheLock.unlock()
            return cachedPlaybackEvents
        }
        eventCacheLock.unlock()
        let events = CursorMotion.playbackEvents(model.interactionEvents, clips: model.clips)
        eventCacheLock.lock()
        cachedPlaybackEvents = events
        eventCacheLock.unlock()
        return events
    }

    private func positionEvents(for model: StudioRenderModel) -> [InteractionEvent] {
        eventCacheLock.lock()
        if let cachedPositionEvents {
            eventCacheLock.unlock()
            return cachedPositionEvents
        }
        eventCacheLock.unlock()
        let events = CursorMotion.positionEvents(playbackEvents(for: model))
        eventCacheLock.lock()
        cachedPositionEvents = events
        eventCacheLock.unlock()
        return events
    }

    private func staticRenderedImage(key: String, bounds: CGRect, create: () -> CIImage) -> CIImage {
        staticRenderLock.lock()
        if let cached = staticRenderCache[key] {
            staticRenderLock.unlock()
            return cached
        }
        staticRenderLock.unlock()
        let image = create()
        let rendered: CIImage
        if let cgImage = ciContext.createCGImage(image, from: bounds) {
            rendered = CIImage(cgImage: cgImage)
        } else {
            rendered = image
        }
        staticRenderLock.lock()
        staticRenderCache[key] = rendered
        staticRenderLock.unlock()
        return rendered
    }

    func cancelAllPendingVideoCompositionRequests() {
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let model = RenderModelStore.shared.get() else {
                request.finish(with: StudioError.exportFailed("The renderer was not configured."))
                return
            }

            do {
                let time = max(0, request.compositionTime.seconds)
                var screenImage: CIImage?
                if !model.clipVideoTrackIDs.isEmpty {
                    var frames: [UUID: CIImage] = [:]
                    for (clipID, trackID) in model.clipVideoTrackIDs {
                        if let buffer = request.sourceFrame(byTrackID: trackID) {
                            frames[clipID] = CIImage(cvPixelBuffer: buffer)
                        }
                    }
                    screenImage = transitionBlendedImage(at: time, frames: frames, model: model)
                }
                if screenImage == nil {
                    guard let screenBuffer = request.sourceFrame(byTrackID: request.sourceTrackIDs.first?.int32Value ?? model.screenTrackID) else {
                        throw StudioError.exportFailed("The screen frame was unavailable.")
                    }
                    screenImage = CIImage(cvPixelBuffer: screenBuffer)
                }
                guard let screenImage else {
                    throw StudioError.exportFailed("The screen frame was unavailable.")
                }

                var cameraImage: CIImage?
                if !model.clipCameraTrackIDs.isEmpty {
                    var frames: [UUID: CIImage] = [:]
                    for (clipID, trackID) in model.clipCameraTrackIDs {
                        if let buffer = request.sourceFrame(byTrackID: trackID) {
                            frames[clipID] = CIImage(cvPixelBuffer: buffer)
                        }
                    }
                    cameraImage = transitionBlendedImage(at: time, frames: frames, model: model)
                }
                if cameraImage == nil, let cameraTrackID = model.cameraTrackID,
                   let cameraBuffer = request.sourceFrame(byTrackID: cameraTrackID) {
                    cameraImage = CIImage(cvPixelBuffer: cameraBuffer)
                }

                let image = renderFrame(
                    screen: screenImage,
                    camera: cameraImage,
                    at: time,
                    model: model
                )
                guard let output = request.renderContext.newPixelBuffer() else {
                    throw StudioError.exportFailed("Could not allocate an output frame.")
                }
                ciContext.render(image, to: output, bounds: CGRect(origin: .zero, size: model.outputSize), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                request.finish(withComposedVideoFrame: output)
            } catch {
                request.finish(with: error)
            }
        }
    }


    /// Blends simultaneous per-clip frames according to the structural overlap
    /// weights owned by TimelineMapper. RGB and alpha are both scaled before
    /// addition; compositing weighted opaque images with ordinary `over` would
    /// not sum to a linear dissolve.
    private func transitionBlendedImage(at time: Double, frames: [UUID: CIImage], model: StudioRenderModel) -> CIImage? {
        guard !frames.isEmpty else { return nil }
        let states = TimelineMapper.transitionStates(at: time, in: model.clips)
        var weighted: [(image: CIImage, weight: Double)] = []
        for state in states {
            guard state.weight > 0.0005, let image = frames[state.clip.id] else { continue }
            weighted.append((image, min(1, max(0, state.weight))))
        }
        if weighted.isEmpty, let state = states.max(by: { $0.weight < $1.weight }), let image = frames[state.clip.id] {
            weighted.append((image, 1))
        }
        guard !weighted.isEmpty else { return nil }
        if weighted.count == 1 { return weighted[0].image }
        let total = max(0.0001, weighted.reduce(0) { $0 + $1.weight })
        let extent = weighted[0].image.extent
        var blended: CIImage?
        for item in weighted {
            let weight = CGFloat(item.weight / total)
            let scaled = item.image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: weight, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: weight, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: weight, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: weight)
            ]).cropped(to: extent)
            if let existing = blended {
                blended = scaled.applyingFilter("CIAdditionCompositing", parameters: [
                    kCIInputBackgroundImageKey: existing
                ]).cropped(to: extent)
            } else {
                blended = scaled
            }
        }
        return blended?.cropped(to: extent)
    }

    private func renderFrame(screen: CIImage, camera: CIImage?, at time: Double, model originalModel: StudioRenderModel) -> CIImage {
        var model = originalModel
        if activeCameraLayout(at: time, layouts: model.cameraLayouts)?.mode == .split {
            model.videoRect = CGRect(
                x: model.videoRect.minX,
                y: model.videoRect.minY,
                width: model.videoRect.width * 0.62,
                height: model.videoRect.height
            )
        }
        let outputRect = CGRect(origin: .zero, size: model.outputSize)
        let backgroundKey = "background-\(Int(outputRect.width))x\(Int(outputRect.height))-\(model.settings.backgroundHex)-\(model.settings.backgroundGradientHex)-\(model.settings.backgroundStyle.rawValue)-\(model.settings.backgroundImagePath ?? "")"
        let background = staticRenderedImage(key: backgroundKey, bounds: outputRect) {
            self.backgroundImage(model: model, rect: outputRect)
        }
        var canvas = CIImage(color: .clear).cropped(to: outputRect)

        if model.settings.shadow > 0.01,
           RenderBitmaps.roundedMask(size: model.videoRect.size, radius: CGFloat(model.settings.cornerRadius)) != nil {
            let shadowKey = "shadow-\(Int(model.videoRect.minX))-\(Int(model.videoRect.minY))-\(Int(model.videoRect.width))x\(Int(model.videoRect.height))-\(Int(model.settings.cornerRadius))-\(model.settings.shadow)"
            let shadow = staticRenderedImage(key: shadowKey, bounds: outputRect) {
                guard let shadowMask = RenderBitmaps.roundedMask(size: model.videoRect.size, radius: CGFloat(model.settings.cornerRadius)) else {
                    return CIImage(color: .clear).cropped(to: outputRect)
                }
                let shadowColor = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: model.settings.shadow)).cropped(to: shadowMask.extent)
                return shadowColor
                    .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: shadowMask])
                    .applyingGaussianBlur(sigma: 22)
                    .transformed(by: CGAffineTransform(translationX: model.videoRect.minX, y: model.videoRect.minY - 16))
                    .cropped(to: outputRect)
            }
            canvas = shadow.composited(over: canvas)
        }

        let positionEvents = positionEvents(for: model)
        let zoom = zoomState(at: time, zooms: model.zooms, events: positionEvents, settings: model.settings)
        let contentTransform = contentTransform(at: time, model: model)
        let transformedSource = screen.transformed(by: contentTransform)
        let gradedSource = ColorLUT.apply(to: transformedSource, path: model.settings.colorLUTPath)
        let maskedSource = applyMasks(to: gradedSource, at: time, model: model, contentTransform: contentTransform)
        var videoImage = maskedSource.transformed(by: contentZoomTransform(contentTransform: contentTransform, zoom: zoom, model: model))
        if model.settings.motionBlur {
            let before = zoomState(at: max(0, time - 0.045), zooms: model.zooms, events: positionEvents, settings: model.settings)
            let after = zoomState(at: time + 0.045, zooms: model.zooms, events: positionEvents, settings: model.settings)
            let motionAmount = abs(after.scale - before.scale) + abs(after.centerX - before.centerX) + abs(after.centerY - before.centerY)
            if motionAmount > 0.004 {
                let angle = atan2(after.centerY - before.centerY, after.centerX - before.centerX)
                let radius = min(10.0, 4.0 + 18.0 * motionAmount)
                videoImage = videoImage.applyingFilter("CIMotionBlur", parameters: [
                    kCIInputRadiusKey: radius,
                    kCIInputAngleKey: angle.isFinite ? angle : 0
                ]).cropped(to: model.videoRect)
            }
        }
        let clippedVideo = clipToRoundedRect(videoImage, rect: model.videoRect, radius: CGFloat(model.settings.cornerRadius))
        if model.settings.deviceFrame != .none {
            let frameKey = "device-frame-\(model.settings.deviceFrame.rawValue)-\(Int(model.videoRect.minX))-\(Int(model.videoRect.minY))-\(Int(model.videoRect.width))x\(Int(model.videoRect.height))"
            let frame = staticRenderedImage(key: frameKey, bounds: outputRect) {
                self.deviceFrameImage(style: model.settings.deviceFrame, videoRect: model.videoRect) ?? CIImage(color: .clear).cropped(to: outputRect)
            }
            canvas = frame.composited(over: canvas)
        }
        canvas = clippedVideo.composited(over: canvas)

        if let camera, let layout = activeCameraLayout(at: time, layouts: model.cameraLayouts), layout.mode != .hidden {
            var effectiveLayout = layout
            let fadeIn = min(1, max(0, (time - layout.start) / 0.28))
            let fadeOut = min(1, max(0, (layout.end - time) / 0.28))
            effectiveLayout.opacity *= max(0, min(fadeIn, fadeOut))
            if layout.mode == .overlay, zoom.scale > 1.01 {
                effectiveLayout.size = max(0.08, layout.size / min(zoom.scale, 2.4))
            }
            let cameraRect = cameraFrameRect(layout: effectiveLayout, videoRect: model.videoRect, outputRect: outputRect)
            let guidedCamera = faceCenteredCameraImage(camera, targetAspect: cameraRect.width / max(1, cameraRect.height))
            var cameraContent = applyCameraColorPreset(fill(image: guidedCamera, in: cameraRect), preset: layout.colorPreset)
            if layout.mode == .cutout {
                cameraContent = personCutout(cameraContent)
            }
            let preparedCamera = clipToRoundedRect(cameraContent, rect: cameraRect, radius: layout.mode == .cutout ? 0 : CGFloat(layout.cornerRadius))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(layout.opacity))
                ])
            if layout.borderWidth > 0, let border = RenderBitmaps.roundedOutline(size: cameraRect.size, radius: CGFloat(layout.cornerRadius), lineWidth: CGFloat(layout.borderWidth)) {
                let positionedBorder = border.transformed(by: CGAffineTransform(translationX: cameraRect.minX, y: cameraRect.minY))
                canvas = positionedBorder.composited(over: canvas)
            }
            canvas = preparedCamera.composited(over: canvas)
        }

        if model.settings.cursorEnabled {
            canvas = renderInteractionCursor(at: time, model: model, contentTransform: contentTransform).composited(over: canvas)
        }

        canvas = renderAnnotations(at: time, model: model, zoom: zoom, contentTransform: contentTransform, over: canvas)
        canvas = presentationRotated(canvas, outputRect: outputRect, settings: model.settings, time: time)
            .composited(over: background)

        if model.settings.captionsEnabled, let caption = activeCaption(at: time, captions: model.captions) {
            if let textImage = RenderBitmaps.captionImage(text: caption.text, fontSize: CGFloat(caption.fontSize)) {
                let extent = textImage.extent
                let x = outputRect.midX - extent.width / 2
                let y = outputRect.height * CGFloat(1 - caption.positionY) - extent.height / 2
                canvas = textImage.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: canvas)
            }
        }

        if model.settings.keyboardOverlayEnabled, let overlay = activeShortcut(at: time, shortcuts: model.shortcuts, events: model.interactionEvents, clips: model.clips) {
            if let keyImage = RenderBitmaps.keyImage(text: overlay) {
                let x = outputRect.width * 0.055
                let y = outputRect.height * 0.06
                canvas = keyImage.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: canvas)
            }
        }

        canvas = renderTitleCards(at: time, model: model, over: canvas, outputRect: outputRect)
        canvas = applyClipTransition(to: canvas, at: time, model: model, outputRect: outputRect)
        return canvas.cropped(to: outputRect)
    }

    private func renderTitleCards(at time: Double, model: StudioRenderModel, over input: CIImage, outputRect: CGRect) -> CIImage {
        var canvas = input
        for card in model.titleCards where time >= card.start && time <= card.end {
            let opacity = CGFloat(card.opacity(at: time))
            guard opacity > 0.001 else { continue }
            if (card.template == .intro || card.template == .outro), card.dim > 0.01 {
                let dim = CIImage(color: CIColor(red: 0.005, green: 0.008, blue: 0.018, alpha: CGFloat(max(0, min(0.86, card.dim))) * opacity)).cropped(to: outputRect)
                canvas = dim.composited(over: canvas)
            }
            guard var cardImage = RenderBitmaps.titleCardImage(card: card, outputWidth: outputRect.width) else { continue }
            let entrance = min(1, max(0, (time - card.start) / 0.34))
            let easedEntrance = entrance * entrance * (3 - 2 * entrance)
            let scale = 0.94 + 0.06 * easedEntrance
            cardImage = cardImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            cardImage = cardImage.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)
            ]).cropped(to: cardImage.extent)
            let extent = cardImage.extent
            let x = outputRect.width * CGFloat(max(0.04, min(0.96, card.x))) - extent.width / 2
            let y = outputRect.height * CGFloat(1 - max(0.04, min(0.96, card.y))) - extent.height / 2 + (1 - easedEntrance) * 12
            canvas = cardImage.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: canvas)
        }
        return canvas
    }

    private func applyClipTransition(to input: CIImage, at time: Double, model: StudioRenderModel, outputRect: CGRect) -> CIImage {
        let ranges = TimelineMapper.ranges(for: model.clips)
        guard ranges.count > 1 else { return input }
        var output = input
        // Legacy dip/flash/blur treatments are boundary-local overlays. Each
        // edge can override the project-wide default; structural crossfade
        // edges are already blended from two lanes and intentionally skip this
        // post-processed layer.
        for (index, range) in ranges.dropLast().enumerated() {
            let style = TimelineMapper.transitionStyle(after: index, in: model.clips, settings: model.settings)
            guard style != "cut", style != "none", style != "off", style != "crossfade", style != "overlap" else { continue }
            let duration = TimelineMapper.transitionDuration(after: index, in: model.clips, settings: model.settings)
            let distance = abs(time - range.end)
            let half = duration / 2
            guard distance < half else { continue }
            let linear = 1 - distance / half
            let strongest = linear * linear * (3 - 2 * linear)
            guard strongest > 0.001 else { continue }
            if style == "blur" {
                let blurred = output.applyingGaussianBlur(sigma: 18 * strongest).cropped(to: outputRect)
                let shade = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.18 * strongest)).cropped(to: outputRect)
                output = shade.composited(over: blurred).cropped(to: outputRect)
            } else if style == "flash" || style == "white" {
                let flash = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.82 * strongest)).cropped(to: outputRect)
                output = flash.composited(over: output).cropped(to: outputRect)
            } else {
                let fade = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.88 * strongest)).cropped(to: outputRect)
                output = fade.composited(over: output).cropped(to: outputRect)
            }
        }
        return output
    }

    private func presentationRotated(_ image: CIImage, outputRect: CGRect, settings: ProjectSettings, time: Double) -> CIImage {
        guard settings.deviceFrame != .none else { return image.cropped(to: outputRect) }
        var rollDegrees = max(-18, min(18, settings.deviceFrameRotation))
        var yaw = max(-1, min(1, settings.deviceFrameYaw)) * 0.42
        var pitch = max(-1, min(1, settings.deviceFramePitch)) * 0.34
        var bobX: CGFloat = 0
        var bobY: CGFloat = 0

        // Commercial screen-demo tools rarely hold a perspective mockup perfectly still.
        // The motion below is deliberately subtle and deterministic: sine/cosine offsets
        // produce a seamless loop, while user-facing amount/speed controls keep the effect
        // suitable for both calm product demos and more energetic social videos.
        let motion = settings.deviceFrameMotion.lowercased()
        let amount = max(0, min(1, settings.deviceFrameMotionAmount))
        if motion != "none", amount > 0.001 {
            let speed = max(0.05, min(1.5, settings.deviceFrameMotionSpeed))
            let phase = time * speed * .pi * 2
            if motion == "orbit" {
                yaw += sin(phase) * 0.18 * amount
                pitch += cos(phase) * 0.085 * amount
                rollDegrees += sin(phase + .pi / 3) * 1.7 * amount
            } else {
                yaw += sin(phase * 0.72) * 0.075 * amount
                pitch += cos(phase * 0.58) * 0.045 * amount
                rollDegrees += sin(phase * 0.5) * 0.7 * amount
                bobX = sin(phase * 0.66) * 7 * amount
                bobY = cos(phase * 0.52) * 9 * amount
            }
        }

        let roll = rollDegrees * .pi / 180
        guard abs(roll) > 0.0001 || abs(yaw) > 0.0001 || abs(pitch) > 0.0001 || abs(bobX) > 0.01 || abs(bobY) > 0.01 else {
            return image.cropped(to: outputRect)
        }
        var rotated = image.cropped(to: outputRect).applyingFilter("CIPerspectiveRotate", parameters: [
            "inputPitch": pitch,
            "inputYaw": yaw,
            "inputRoll": roll,
            "inputFocalLength": max(outputRect.width, outputRect.height) * 1.7
        ])
        if bobX != 0 || bobY != 0 {
            rotated = rotated.transformed(by: CGAffineTransform(translationX: bobX, y: bobY))
        }
        return rotated.cropped(to: outputRect)
    }

    private func deviceFrameImage(style: DeviceFrameStyle, videoRect: CGRect) -> CIImage? {
        guard style != .none else { return nil }
        let inset: CGFloat
        let topInset: CGFloat
        let bottomInset: CGFloat
        let radius: CGFloat
        let color: CIColor
        switch style {
        case .none:
            return nil
        case .browser:
            inset = 9
            topInset = 46
            bottomInset = 9
            radius = 18
            color = CIColor(red: 0.09, green: 0.1, blue: 0.13, alpha: 0.98)
        case .macBook:
            inset = 18
            topInset = 18
            bottomInset = 34
            radius = 18
            color = CIColor(red: 0.025, green: 0.028, blue: 0.035, alpha: 1)
        case .iPhone:
            inset = 16
            topInset = 16
            bottomInset = 16
            radius = 38
            color = CIColor(red: 0.018, green: 0.02, blue: 0.025, alpha: 1)
        }
        let outer = CGRect(
            x: videoRect.minX - inset,
            y: videoRect.minY - bottomInset,
            width: videoRect.width + inset * 2,
            height: videoRect.height + topInset + bottomInset
        )
        guard let mask = RenderBitmaps.roundedMask(size: outer.size, radius: radius) else { return nil }
        var image = CIImage(color: color)
            .cropped(to: mask.extent)
            .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            .transformed(by: CGAffineTransform(translationX: outer.minX, y: outer.minY))

        if style == .macBook {
            let baseSize = CGSize(width: outer.width + 54, height: 15)
            if let baseMask = RenderBitmaps.roundedMask(size: baseSize, radius: 7) {
                let base = CIImage(color: CIColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1))
                    .cropped(to: baseMask.extent)
                    .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: baseMask])
                    .transformed(by: CGAffineTransform(translationX: outer.midX - baseSize.width / 2, y: outer.minY - 13))
                image = base.composited(over: image)
            }
        }

        if style == .browser {
            let dotColors = [
                CIColor(red: 1, green: 0.37, blue: 0.34, alpha: 1),
                CIColor(red: 1, green: 0.75, blue: 0.22, alpha: 1),
                CIColor(red: 0.18, green: 0.8, blue: 0.35, alpha: 1)
            ]
            for (index, dotColor) in dotColors.enumerated() {
                let diameter: CGFloat = 11
                if let dotMask = RenderBitmaps.roundedMask(size: CGSize(width: diameter, height: diameter), radius: diameter / 2) {
                    let dot = CIImage(color: dotColor)
                        .cropped(to: dotMask.extent)
                        .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: dotMask])
                        .transformed(by: CGAffineTransform(translationX: outer.minX + 20 + CGFloat(index) * 20, y: outer.maxY - 29))
                    image = dot.composited(over: image)
                }
            }
            let barSize = CGSize(width: max(80, outer.width - 112), height: 22)
            if let barMask = RenderBitmaps.roundedMask(size: barSize, radius: 11) {
                let bar = CIImage(color: CIColor(red: 0.19, green: 0.2, blue: 0.24, alpha: 1))
                    .cropped(to: barMask.extent)
                    .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: barMask])
                    .transformed(by: CGAffineTransform(translationX: outer.minX + 86, y: outer.maxY - 34))
                image = bar.composited(over: image)
            }
        } else if style == .iPhone {
            let pillSize = CGSize(width: min(112, outer.width * 0.24), height: 9)
            if let pillMask = RenderBitmaps.roundedMask(size: pillSize, radius: pillSize.height / 2) {
                let pill = CIImage(color: CIColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1))
                    .cropped(to: pillMask.extent)
                    .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: pillMask])
                    .transformed(by: CGAffineTransform(translationX: outer.midX - pillSize.width / 2, y: outer.maxY - 13))
                image = pill.composited(over: image)
            }
        }
        return image
    }

    private func faceCenteredCameraImage(_ image: CIImage, targetAspect: CGFloat) -> CIImage {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let face = request.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) else { return image }
            let extent = image.extent
            let faceCenter = CGPoint(
                x: extent.minX + (face.boundingBox.midX) * extent.width,
                y: extent.minY + (face.boundingBox.midY) * extent.height
            )
            var cropWidth = min(extent.width, extent.height * targetAspect)
            var cropHeight = cropWidth / targetAspect
            cropWidth *= 0.92
            cropHeight *= 0.92
            let x = min(max(extent.minX, faceCenter.x - cropWidth / 2), extent.maxX - cropWidth)
            let y = min(max(extent.minY, faceCenter.y - cropHeight / 2), extent.maxY - cropHeight)
            return image.cropped(to: CGRect(x: x, y: y, width: cropWidth, height: cropHeight))
        } catch {
            return image
        }
    }

    private func applyCameraColorPreset(_ image: CIImage, preset: CameraColorPreset) -> CIImage {
        switch preset {
        case .natural:
            return image
        case .vivid:
            return image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.35,
                kCIInputContrastKey: 1.08,
                kCIInputBrightnessKey: 0.02
            ])
        case .mono:
            return image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0,
                kCIInputContrastKey: 1.08,
                kCIInputBrightnessKey: 0
            ])
        case .warm:
            return image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.08, y: 0.02, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0.02, z: 0.9, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
        case .cool:
            return image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.92, y: 0, z: 0.02, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0.02, z: 1.1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
        }
    }

    private func personCutout(_ image: CIImage) -> CIImage {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else { return image }
            let mask = CIImage(cvPixelBuffer: observation.pixelBuffer)
            let extent = image.extent
            let scaleX = extent.width / max(1, mask.extent.width)
            let scaleY = extent.height / max(1, mask.extent.height)
            let scaledMask = mask.transformed(by: CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY, tx: extent.minX, ty: extent.minY))
            let clear = CIImage.clear.cropped(to: extent)
            return image.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: scaledMask
            ]).cropped(to: extent)
        } catch {
            return image
        }
    }

    private func backgroundImage(model: StudioRenderModel, rect: CGRect) -> CIImage {
        let bottom = ciColor(hex: model.settings.backgroundHex)
        let top = ciColor(hex: model.settings.backgroundGradientHex)
        var base = CIImage(color: bottom).cropped(to: rect)
        if model.settings.backgroundStyle != .solid, let filter = CIFilter(name: "CILinearGradient") {
            filter.setValue(CIVector(x: rect.midX, y: rect.minY), forKey: "inputPoint0")
            filter.setValue(CIVector(x: rect.midX, y: rect.maxY), forKey: "inputPoint1")
            filter.setValue(bottom, forKey: "inputColor0")
            filter.setValue(top, forKey: "inputColor1")
            if let gradient = filter.outputImage {
                base = gradient.cropped(to: rect)
            }
        }

        if let imagePath = model.settings.backgroundImagePath,
           let image = RenderBitmaps.fileImage(path: imagePath) {
            let filled = fill(image: image, in: rect).cropped(to: rect)
            let dimmed = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.28)).cropped(to: rect).composited(over: filled)
            base = dimmed.cropped(to: rect)
        }

        switch model.settings.backgroundStyle {
        case .solid, .gradient:
            return base
        case .grid:
            let lineColor = CIColor(red: 1, green: 1, blue: 1, alpha: 0.065)
            var grid = base
            var x = rect.minX
            while x <= rect.maxX {
                grid = CIImage(color: lineColor).cropped(to: CGRect(x: x, y: rect.minY, width: 1, height: rect.height)).composited(over: grid)
                x += 72
            }
            var y = rect.minY
            while y <= rect.maxY {
                grid = CIImage(color: lineColor).cropped(to: CGRect(x: rect.minX, y: y, width: rect.width, height: 1)).composited(over: grid)
                y += 72
            }
            return grid.cropped(to: rect)
        case .aurora:
            return glowBackground(base: base, rect: rect, glows: [
                (0.2, 0.78, CIColor(red: 0.1, green: 0.65, blue: 1, alpha: 0.4), 0.48),
                (0.82, 0.28, CIColor(red: 0.85, green: 0.22, blue: 1, alpha: 0.35), 0.52),
                (0.54, 0.5, CIColor(red: 0.05, green: 1, blue: 0.64, alpha: 0.2), 0.38)
            ])
        case .sunset:
            return glowBackground(base: base, rect: rect, glows: [
                (0.22, 0.22, CIColor(red: 1, green: 0.32, blue: 0.28, alpha: 0.36), 0.54),
                (0.76, 0.78, CIColor(red: 0.6, green: 0.18, blue: 1, alpha: 0.32), 0.5),
                (0.5, 0.12, CIColor(red: 1, green: 0.72, blue: 0.24, alpha: 0.22), 0.42)
            ])
        case .ocean:
            return glowBackground(base: base, rect: rect, glows: [
                (0.18, 0.72, CIColor(red: 0.02, green: 0.72, blue: 0.78, alpha: 0.35), 0.5),
                (0.82, 0.24, CIColor(red: 0.04, green: 0.2, blue: 0.95, alpha: 0.38), 0.54),
                (0.56, 0.55, CIColor(red: 0.02, green: 1, blue: 0.55, alpha: 0.17), 0.36)
            ])
        case .mesh:
            return glowBackground(base: base, rect: rect, glows: [
                (0.1, 0.82, CIColor(red: 1, green: 0.18, blue: 0.45, alpha: 0.28), 0.42),
                (0.86, 0.78, CIColor(red: 0.1, green: 0.65, blue: 1, alpha: 0.32), 0.46),
                (0.2, 0.16, CIColor(red: 1, green: 0.72, blue: 0.12, alpha: 0.24), 0.44),
                (0.78, 0.18, CIColor(red: 0.62, green: 0.2, blue: 1, alpha: 0.28), 0.48)
            ])
        case .studio:
            return vignetteBackground(glowBackground(base: base, rect: rect, glows: [
                (0.5, 0.62, CIColor(red: 0.36, green: 0.46, blue: 0.72, alpha: 0.2), 0.56),
                (0.5, 0.15, CIColor(red: 1, green: 0.82, blue: 0.54, alpha: 0.09), 0.38)
            ]), rect: rect, strength: 0.34)
        case .forest:
            return glowBackground(base: base, rect: rect, glows: [
                (0.16, 0.75, CIColor(red: 0.04, green: 0.55, blue: 0.28, alpha: 0.34), 0.5),
                (0.84, 0.22, CIColor(red: 0.18, green: 0.85, blue: 0.42, alpha: 0.22), 0.48),
                (0.52, 0.5, CIColor(red: 0.64, green: 0.92, blue: 0.34, alpha: 0.13), 0.36)
            ])
        case .neon:
            return glowBackground(base: base, rect: rect, glows: [
                (0.1, 0.82, CIColor(red: 0, green: 0.95, blue: 1, alpha: 0.34), 0.42),
                (0.88, 0.2, CIColor(red: 1, green: 0.05, blue: 0.62, alpha: 0.36), 0.48),
                (0.55, 0.55, CIColor(red: 0.45, green: 0.08, blue: 1, alpha: 0.22), 0.42)
            ])
        case .monochrome:
            return vignetteBackground(glowBackground(base: base, rect: rect, glows: [
                (0.2, 0.82, CIColor(red: 0.86, green: 0.86, blue: 0.86, alpha: 0.16), 0.5),
                (0.82, 0.2, CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 0.28), 0.52)
            ]), rect: rect, strength: 0.22)
        case .paper:
            return grainBackground(base, rect: rect, alpha: 0.045)
        case .waves:
            return waveBackground(base: glowBackground(base: base, rect: rect, glows: [
                (0.2, 0.8, CIColor(red: 0.05, green: 0.55, blue: 1, alpha: 0.22), 0.48),
                (0.78, 0.18, CIColor(red: 0.2, green: 0.12, blue: 0.86, alpha: 0.24), 0.5)
            ]), rect: rect)
        }
    }

    private func vignetteBackground(_ base: CIImage, rect: CGRect, strength: CGFloat) -> CIImage {
        guard let filter = CIFilter(name: "CIRadialGradient") else { return base }
        filter.setValue(CIVector(x: rect.midX, y: rect.midY), forKey: "inputCenter")
        filter.setValue(min(rect.width, rect.height) * 0.38, forKey: "inputRadius0")
        filter.setValue(max(rect.width, rect.height) * 0.72, forKey: "inputRadius1")
        filter.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 0), forKey: "inputColor0")
        filter.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: strength), forKey: "inputColor1")
        guard let shade = filter.outputImage?.cropped(to: rect) else { return base }
        return shade.composited(over: base).cropped(to: rect)
    }

    private func grainBackground(_ base: CIImage, rect: CGRect, alpha: CGFloat) -> CIImage {
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage?.cropped(to: rect) else { return base }
        let monochrome = noise.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0,
            kCIInputContrastKey: 0.35,
            kCIInputBrightnessKey: -0.22
        ]).applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
        ]).cropped(to: rect)
        return monochrome.composited(over: base).cropped(to: rect)
    }

    private func waveBackground(base: CIImage, rect: CGRect) -> CIImage {
        var output = base
        let stripeColor = CIColor(red: 1, green: 1, blue: 1, alpha: 0.045)
        for index in -5..<18 {
            let stripe = CIImage(color: stripeColor).cropped(to: CGRect(x: 0, y: 0, width: rect.width * 1.8, height: 3))
                .transformed(by: CGAffineTransform(translationX: -rect.width * 0.25, y: CGFloat(index) * 42)
                    .rotated(by: -0.22))
                .cropped(to: rect)
            output = stripe.composited(over: output)
        }
        return output.cropped(to: rect)
    }

    private func glowBackground(base: CIImage, rect: CGRect, glows: [(CGFloat, CGFloat, CIColor, CGFloat)]) -> CIImage {
        var output = base
        for (xRatio, yRatio, color, radiusRatio) in glows {
            if let filter = CIFilter(name: "CIRadialGradient") {
                let center = CIVector(x: rect.width * xRatio, y: rect.height * yRatio)
                filter.setValue(center, forKey: "inputCenter")
                filter.setValue(1, forKey: "inputRadius0")
                filter.setValue(rect.width * radiusRatio, forKey: "inputRadius1")
                filter.setValue(color, forKey: "inputColor0")
                filter.setValue(CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0), forKey: "inputColor1")
                if let glow = filter.outputImage?.cropped(to: rect) {
                    output = glow.composited(over: output)
                }
            }
        }
        return output.cropped(to: rect)
    }

    private func contentTransform(at time: Double, model: StudioRenderModel) -> CGAffineTransform {
        let source = CGSize(width: max(1, model.naturalVideoSize.width), height: max(1, model.naturalVideoSize.height))
        let rect = model.videoRect
        let smartVertical = model.settings.exportSmartVerticalReframe
            && model.outputSize.height > model.outputSize.width
            && source.width > source.height
            && rect.height > rect.width
        if smartVertical {
            let scale = max(rect.width / source.width, rect.height / source.height)
            let scaledWidth = source.width * scale
            let scaledHeight = source.height * scale
            let events = positionEvents(for: model)
            let cursor = CursorMotion.smoothedPosition(at: time, events: events, amount: max(0.78, model.settings.cursorSmoothingAmount))
            let plannedZoom = zoomState(at: time, zooms: model.zooms, events: events, settings: model.settings)
            let focusX = CGFloat(cursor?.x ?? plannedZoom.centerX)
            var tx = rect.midX - scaledWidth * focusX
            if scaledWidth <= rect.width + 0.5 {
                tx = rect.midX - scaledWidth / 2
            } else {
                tx = min(rect.minX, max(rect.maxX - scaledWidth, tx))
            }
            let ty = rect.midY - scaledHeight / 2
            return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
        }
        let scale = min(rect.width / source.width, rect.height / source.height)
        let width = source.width * scale
        let height = source.height * scale
        return CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: rect.midX - width / 2,
            ty: rect.midY - height / 2
        )
    }

    private func contentPoint(x: Double, y: Double, model: StudioRenderModel, contentTransform: CGAffineTransform) -> CGPoint {
        // Interaction coordinates are normalized from the visual top-left. CIImage coordinates
        // are bottom-left based, so y is inverted before applying the same affine as the pixels.
        CGPoint(
            x: model.naturalVideoSize.width * CGFloat(x),
            y: model.naturalVideoSize.height * (1 - CGFloat(y))
        ).applying(contentTransform)
    }

    private func contentZoomTransform(contentTransform: CGAffineTransform, zoom: (scale: Double, centerX: Double, centerY: Double), model: StudioRenderModel) -> CGAffineTransform {
        guard zoom.scale > 1.001 else { return .identity }
        let scale = CGFloat(zoom.scale)
        let focus = contentPoint(x: zoom.centerX, y: zoom.centerY, model: model, contentTransform: contentTransform)
        return CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: model.videoRect.midX - focus.x * scale,
            ty: model.videoRect.midY - focus.y * scale
        )
    }

    private func fit(image: CIImage, in rect: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scale = min(rect.width / extent.width, rect.height / extent.height)
        let width = extent.width * scale
        let height = extent.height * scale
        let tx = rect.midX - width / 2 - extent.minX * scale
        let ty = rect.midY - height / 2 - extent.minY * scale
        return image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
    }

    private func fill(image: CIImage, in rect: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scale = max(rect.width / extent.width, rect.height / extent.height)
        let width = extent.width * scale
        let height = extent.height * scale
        let tx = rect.midX - width / 2 - extent.minX * scale
        let ty = rect.midY - height / 2 - extent.minY * scale
        return image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
    }

    private func zoomTransform(rect: CGRect, zoom: (scale: Double, centerX: Double, centerY: Double)) -> CGAffineTransform {
        guard zoom.scale > 1.001 else { return .identity }
        let scale = CGFloat(zoom.scale)
        let focusX = rect.minX + rect.width * CGFloat(zoom.centerX)
        let focusY = rect.minY + rect.height * (1 - CGFloat(zoom.centerY))
        // Stay-inside behavior is controlled when the zoom focus is calculated.
        // The transform itself intentionally does not re-clamp, because users can
        // disable clipping for a freer pan/crop look.
        let tx = rect.midX - focusX * scale
        let ty = rect.midY - focusY * scale
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
    }

    private func applyZoom(_ image: CIImage, rect: CGRect, zoom: (scale: Double, centerX: Double, centerY: Double)) -> CIImage {
        guard zoom.scale > 1.001 else { return image }
        return image.transformed(by: zoomTransform(rect: rect, zoom: zoom))
    }

    private func clipToRoundedRect(_ image: CIImage, rect: CGRect, radius: CGFloat) -> CIImage {
        guard radius > 0.5, let mask = RenderBitmaps.roundedMask(size: rect.size, radius: radius) else {
            return image.cropped(to: rect)
        }
        let positionedMask = mask.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        let transparent = CIImage(color: .clear).cropped(to: rect.union(image.extent))
        if let filter = CIFilter(name: "CIBlendWithAlphaMask") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(transparent, forKey: kCIInputBackgroundImageKey)
            filter.setValue(positionedMask, forKey: kCIInputMaskImageKey)
            if let output = filter.outputImage {
                return output.cropped(to: rect)
            }
        }
        return image.cropped(to: rect)
    }

    private func applyMasks(to video: CIImage, at time: Double, model: StudioRenderModel, contentTransform: CGAffineTransform) -> CIImage {
        var output = video
        for mask in model.masks where time >= mask.start && time <= mask.end {
            let lowerLeft = contentPoint(x: mask.x, y: mask.y + mask.height, model: model, contentTransform: contentTransform)
            let upperRight = contentPoint(x: mask.x + mask.width, y: mask.y, model: model, contentTransform: contentTransform)
            let rect = CGRect(
                x: min(lowerLeft.x, upperRight.x),
                y: min(lowerLeft.y, upperRight.y),
                width: abs(upperRight.x - lowerLeft.x),
                height: abs(upperRight.y - lowerLeft.y)
            ).integral
            guard rect.width > 1, rect.height > 1 else { continue }
            let cropped = output.cropped(to: rect)
            let replacement: CIImage
            switch mask.kind {
            case .blur:
                replacement = cropped.applyingGaussianBlur(sigma: CGFloat(max(1, mask.strength))).cropped(to: rect)
            case .pixelate:
                replacement = cropped.applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: max(4, mask.strength),
                    kCIInputCenterKey: CIVector(x: rect.midX, y: rect.midY)
                ]).cropped(to: rect)
            case .blackout:
                replacement = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: rect)
            }
            output = replacement.composited(over: output).cropped(to: model.videoRect)
        }
        return output
    }

    private func renderInteractionCursor(at time: Double, model: StudioRenderModel, contentTransform: CGAffineTransform) -> CIImage {
        let playbackEvents = playbackEvents(for: model)
        let positionEvents = positionEvents(for: model)
        let outputRect = CGRect(origin: .zero, size: model.outputSize)
        let activeCursorSegment = model.cursorSegments.filter { time >= $0.start && time <= $0.end }.sorted { $0.start < $1.start }.last
        let cursorStyle = activeCursorSegment?.style ?? .arrow
        if activeCursorSegment?.hidden == true {
            return CIImage(color: .clear).cropped(to: outputRect)
        }
        let amount = model.settings.cursorSmoothing ? model.settings.cursorSmoothingAmount : 0
        let customCursorPath = model.settings.cursorCustomImagePath
        let customCursor = customCursorPath.isEmpty ? nil : RenderBitmaps.customCursorImage(path: customCursorPath)
        let usesCustomCursor = customCursor != nil
        guard let cursor = customCursor ?? RenderBitmaps.cursorImage(style: cursorStyle),
              let point = CursorMotion.smoothedPosition(at: time, events: positionEvents, amount: amount)
        else { return CIImage(color: .clear).cropped(to: outputRect) }

        let opacity = CursorMotion.idleOpacity(
            at: time,
            events: positionEvents,
            enabled: model.settings.cursorHideWhenIdle,
            delay: model.settings.cursorIdleDelay
        )
        guard opacity > 0.01 else { return CIImage(color: .clear).cropped(to: outputRect) }

        let zoom = zoomState(at: time, zooms: model.zooms, events: positionEvents, settings: model.settings)
        let transform = contentZoomTransform(contentTransform: contentTransform, zoom: zoom, model: model)
        let sourcePoint = contentPoint(x: point.x, y: point.y, model: model, contentTransform: contentTransform).applying(transform)

        var transformedCursor = cursor
        var cursorScale = CGFloat((activeCursorSegment?.scale ?? 1) * model.settings.cursorScale)
        if model.settings.clickEffects,
           playbackEvents.contains(where: { $0.type == .click && time >= $0.time && time <= $0.time + 0.18 }) {
            cursorScale *= 0.92
        }
        if cursorScale != 1 {
            transformedCursor = transformedCursor.transformed(by: CGAffineTransform(scaleX: cursorScale, y: cursorScale))
        }
        let tilt = CursorMotion.tiltDegrees(at: time, events: positionEvents, enabled: model.settings.cursorTiltWithMotion)
        let rotation = CGFloat((activeCursorSegment?.rotation ?? 0) + tilt) * .pi / 180
        if rotation != 0 {
            let scale = cursorScale
            let hotspot = RenderBitmaps.cursorHotspot(style: cursorStyle)
            let pivotX = hotspot.x * scale
            let pivotY = hotspot.y * scale
            let pivotTransform = CGAffineTransform(translationX: pivotX, y: pivotY)
                .rotated(by: rotation)
                .translatedBy(x: -pivotX, y: -pivotY)
            transformedCursor = transformedCursor.transformed(by: pivotTransform)
        }
        if opacity < 0.999 {
            transformedCursor = transformedCursor.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
            ])
        }
        let layerX: CGFloat
        let layerY: CGFloat
        if usesCustomCursor {
            let hotspotX = CGFloat(max(0, min(1, model.settings.cursorHotspotX)))
            let hotspotY = CGFloat(max(0, min(1, model.settings.cursorHotspotY)))
            layerX = sourcePoint.x - transformedCursor.extent.width * hotspotX
            layerY = sourcePoint.y - transformedCursor.extent.height * (1 - hotspotY)
        } else {
            let hotspot = RenderBitmaps.cursorHotspot(style: cursorStyle)
            layerX = sourcePoint.x - hotspot.x * cursorScale
            layerY = sourcePoint.y - hotspot.y * cursorScale
        }
        var layer = transformedCursor.transformed(by: CGAffineTransform(translationX: layerX, y: layerY))

        let emphasis = model.settings.cursorEmphasis.lowercased()
        if emphasis == "halo" || emphasis == "spotlight" {
            let radius = max(24, min(model.outputSize.width, model.outputSize.height) * CGFloat(max(0.03, min(0.35, model.settings.cursorEmphasisRadius))))
            let center = CIVector(x: sourcePoint.x, y: sourcePoint.y)
            let emphasisImage: CIImage
            if emphasis == "spotlight" {
                let dim = max(0, min(0.85, model.settings.cursorEmphasisDim))
                emphasisImage = CIImage(color: .clear).cropped(to: outputRect).applyingFilter("CIRadialGradient", parameters: [
                    "inputCenter": center,
                    "inputRadius0": radius * 0.72,
                    "inputRadius1": radius,
                    "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
                    "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: dim)
                ]).cropped(to: outputRect)
            } else {
                let haloColor = ciColor(hex: model.settings.cursorEmphasisColorHex)
                let alpha = max(0.08, min(0.9, model.settings.cursorEmphasisDim))
                emphasisImage = CIImage(color: .clear).cropped(to: outputRect).applyingFilter("CIRadialGradient", parameters: [
                    "inputCenter": center,
                    "inputRadius0": radius * 0.18,
                    "inputRadius1": radius,
                    "inputColor0": CIColor(red: haloColor.red, green: haloColor.green, blue: haloColor.blue, alpha: alpha),
                    "inputColor1": CIColor(red: haloColor.red, green: haloColor.green, blue: haloColor.blue, alpha: 0)
                ]).cropped(to: outputRect)
            }
            layer = layer.composited(over: emphasisImage)
        }

        if model.settings.clickEffects,
           let click = playbackEvents.filter({ $0.type == .click && time >= $0.time && time <= $0.time + 0.62 }).last,
           let effect = RenderBitmaps.clickEffect(progress: CGFloat((time - click.time) / 0.62), style: model.settings.clickEffectStyle, colorHex: model.settings.clickEffectColorHex) {
            let clickPoint = contentPoint(x: click.x, y: click.y, model: model, contentTransform: contentTransform).applying(transform)
            let effectX = clickPoint.x - effect.extent.width / 2
            let effectY = clickPoint.y - effect.extent.height / 2
            layer = effect.transformed(by: CGAffineTransform(translationX: effectX, y: effectY)).composited(over: layer)
        }
        return layer.cropped(to: outputRect)
    }

    private func renderAnnotations(at time: Double, model: StudioRenderModel, zoom: (scale: Double, centerX: Double, centerY: Double), contentTransform: CGAffineTransform, over input: CIImage) -> CIImage {
        var canvas = input
        let outputRect = CGRect(origin: .zero, size: model.outputSize)
        let transform = contentZoomTransform(contentTransform: contentTransform, zoom: zoom, model: model)
        func sourcePoint(x: Double, y: Double) -> CGPoint {
            contentPoint(x: x, y: y, model: model, contentTransform: contentTransform).applying(transform)
        }
        for annotation in model.annotations where time >= annotation.start - 0.2 && time <= annotation.end + 0.2 {
            let opacity = annotation.opacity(at: time)
            guard opacity > 0.01 else { continue }
            let color = annotationColor(annotation.style)
            switch annotation.kind {
            case .text:
                let text = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Callout" : annotation.text
                let fontSize = max(18, min(model.outputSize.width, model.outputSize.height) * 0.028 * CGFloat(annotation.size))
                guard let image = RenderBitmaps.annotationTextImage(text: text, fontSize: fontSize, style: annotation.style) else { continue }
                let point = sourcePoint(x: annotation.x, y: annotation.y)
                var positioned = image
                if opacity < 0.999 {
                    positioned = positioned.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
                    ])
                }
                positioned = positioned.transformed(by: CGAffineTransform(translationX: point.x - positioned.extent.width / 2, y: point.y - positioned.extent.height / 2))
                canvas = positioned.composited(over: canvas)
            case .arrow:
                let startPoint = sourcePoint(x: annotation.x, y: annotation.y)
                let endPoint = sourcePoint(x: annotation.endX, y: annotation.endY)
                guard startPoint.distance(to: endPoint) > 8 else { continue }
                let padding = CGFloat(18 * annotation.size + 8)
                let bounds = CGRect(
                    x: min(startPoint.x, endPoint.x) - padding,
                    y: min(startPoint.y, endPoint.y) - padding,
                    width: abs(startPoint.x - endPoint.x) + padding * 2,
                    height: abs(startPoint.y - endPoint.y) + padding * 2
                ).integral.intersection(outputRect.insetBy(dx: -240, dy: -240))
                guard bounds.width > 8, bounds.height > 8,
                      let arrow = RenderBitmaps.arrowImage(
                        bounds: bounds,
                        start: CGPoint(x: startPoint.x - bounds.minX, y: startPoint.y - bounds.minY),
                        end: CGPoint(x: endPoint.x - bounds.minX, y: endPoint.y - bounds.minY),
                        color: color,
                        thickness: CGFloat(5 * annotation.size)
                      ) else { continue }
                var positioned = arrow
                if opacity < 0.999 {
                    positioned = positioned.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
                    ])
                }
                canvas = positioned.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY)).composited(over: canvas)
            case .line:
                let startPoint = sourcePoint(x: annotation.x, y: annotation.y)
                let endPoint = sourcePoint(x: annotation.endX, y: annotation.endY)
                guard startPoint.distance(to: endPoint) > 6 else { continue }
                let padding = CGFloat(8 * annotation.size + 5)
                let bounds = CGRect(
                    x: min(startPoint.x, endPoint.x) - padding,
                    y: min(startPoint.y, endPoint.y) - padding,
                    width: abs(startPoint.x - endPoint.x) + padding * 2,
                    height: abs(startPoint.y - endPoint.y) + padding * 2
                ).integral.intersection(outputRect.insetBy(dx: -160, dy: -160))
                guard bounds.width > 5, bounds.height > 5,
                      var line = RenderBitmaps.lineImage(
                        bounds: bounds,
                        start: CGPoint(x: startPoint.x - bounds.minX, y: startPoint.y - bounds.minY),
                        end: CGPoint(x: endPoint.x - bounds.minX, y: endPoint.y - bounds.minY),
                        color: color,
                        thickness: CGFloat(4.5 * annotation.size)
                      ) else { continue }
                if opacity < 0.999 {
                    line = line.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))])
                }
                canvas = line.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY)).composited(over: canvas)
            case .freehand:
                let transformedPoints = annotation.points.map { sourcePoint(x: $0.x, y: $0.y) }
                guard transformedPoints.count > 1 else { continue }
                let padding = CGFloat(8 * annotation.size + 5)
                let minX = transformedPoints.map(\.x).min() ?? 0
                let maxX = transformedPoints.map(\.x).max() ?? 0
                let minY = transformedPoints.map(\.y).min() ?? 0
                let maxY = transformedPoints.map(\.y).max() ?? 0
                let bounds = CGRect(
                    x: minX - padding,
                    y: minY - padding,
                    width: maxX - minX + padding * 2,
                    height: maxY - minY + padding * 2
                ).integral.intersection(outputRect.insetBy(dx: -160, dy: -160))
                guard bounds.width > 5, bounds.height > 5 else { continue }
                let localPoints = transformedPoints.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) }
                guard var stroke = RenderBitmaps.polylineImage(
                    bounds: bounds,
                    points: localPoints,
                    color: color,
                    thickness: CGFloat(4.5 * annotation.size)
                ) else { continue }
                if opacity < 0.999 {
                    stroke = stroke.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))])
                }
                canvas = stroke.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY)).composited(over: canvas)
            case .rectangle, .ellipse:
                let lowerLeft = sourcePoint(x: annotation.x - annotation.width / 2, y: annotation.y + annotation.height / 2)
                let upperRight = sourcePoint(x: annotation.x + annotation.width / 2, y: annotation.y - annotation.height / 2)
                let rect = CGRect(
                    x: min(lowerLeft.x, upperRight.x),
                    y: min(lowerLeft.y, upperRight.y),
                    width: abs(upperRight.x - lowerLeft.x),
                    height: abs(upperRight.y - lowerLeft.y)
                ).integral
                guard rect.width > 5, rect.height > 5,
                      var shape = RenderBitmaps.shapeImage(
                        bounds: rect.size,
                        kind: annotation.kind,
                        color: color,
                        thickness: CGFloat(4.5 * annotation.size)
                      ) else { continue }
                if opacity < 0.999 {
                    shape = shape.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))])
                }
                canvas = shape.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY)).composited(over: canvas)
            case .spotlight:
                let center = sourcePoint(x: annotation.x, y: annotation.y)
                let width = model.videoRect.width * CGFloat(annotation.width) * CGFloat(zoom.scale)
                let height = model.videoRect.height * CGFloat(annotation.height) * CGFloat(zoom.scale)
                let hole = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height).intersection(outputRect)
                guard hole.width > 4, hole.height > 4 else { continue }
                let alpha = CGFloat(max(0, min(0.9, annotation.dim)) * opacity)
                if alpha > 0.01,
                   let holeMask = RenderBitmaps.roundedMask(size: hole.size, radius: min(18, hole.height / 3)),
                   let invertFilter = CIFilter(name: "CIColorInvert"),
                   let blendFilter = CIFilter(name: "CIBlendWithMask") {
                    let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: outputRect)
                    let positionedHole = holeMask.transformed(by: CGAffineTransform(translationX: hole.minX, y: hole.minY))
                    let mask = positionedHole.composited(over: black).cropped(to: outputRect)
                    invertFilter.setValue(mask, forKey: kCIInputImageKey)
                    if var inverted = invertFilter.outputImage {
                        inverted = inverted.applyingFilter("CIColorMatrix", parameters: [
                            "inputRVector": CIVector(x: alpha, y: 0, z: 0, w: 0),
                            "inputGVector": CIVector(x: 0, y: alpha, z: 0, w: 0),
                            "inputBVector": CIVector(x: 0, y: 0, z: alpha, w: 0),
                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                        ])
                        blendFilter.setValue(black, forKey: kCIInputImageKey)
                        blendFilter.setValue(canvas, forKey: kCIInputBackgroundImageKey)
                        blendFilter.setValue(inverted, forKey: kCIInputMaskImageKey)
                        if let blended = blendFilter.outputImage {
                            canvas = blended.cropped(to: outputRect)
                        }
                    }
                }
                if let outline = RenderBitmaps.roundedOutline(size: hole.size, radius: min(18, hole.height / 3), lineWidth: 3) {
                    var border = outline.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: CGFloat(color.red), y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: CGFloat(color.green), z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(color.blue), w: 0),
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
                    ])
                    border = border.transformed(by: CGAffineTransform(translationX: hole.minX, y: hole.minY))
                    canvas = border.composited(over: canvas)
                }
            }
        }
        return canvas.cropped(to: outputRect)
    }

    private func annotationColor(_ style: AnnotationVisualStyle) -> CIColor {
        switch style {
        case .dark: return CIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1)
        case .light: return CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        case .accent: return CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        case .blue: return CIColor(red: 0.05, green: 0.66, blue: 1, alpha: 1)
        }
    }

    private func activeCameraLayout(at time: Double, layouts: [CameraLayout]) -> CameraLayout? {
        layouts.filter { time >= $0.start && time <= $0.end }.sorted { $0.start < $1.start }.last
    }

    private func activeCaption(at time: Double, captions: [CaptionSegment]) -> CaptionSegment? {
        captions.filter { time >= $0.start && time <= $0.end }.sorted { $0.start < $1.start }.last
    }

    private func activeShortcut(at time: Double, shortcuts: [ShortcutOverlay], events: [InteractionEvent], clips: [TimelineClip]) -> String? {
        if let overlay = shortcuts.filter({ time >= $0.start && time <= $0.end }).sorted(by: { $0.start < $1.start }).last {
            // Whitespace-only key strings render as a meaningless empty pill;
            // treat them as absent rather than drawing chrome with no content.
            let trimmed = overlay.keys.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : overlay.keys
        }
        let playbackEvents = events.compactMap { event -> InteractionEvent? in
            guard let playbackTime = TimelineMapper.playbackTime(forSourceTime: event.time, in: clips) else { return nil }
            var copy = event
            copy.time = playbackTime
            return copy
        }
        guard let event = playbackEvents.filter({ $0.type == .keyDown && time >= $0.time && time <= $0.time + 1.2 }).last else { return nil }
        return event.keys
    }

    private func cameraFrameRect(layout: CameraLayout, videoRect: CGRect, outputRect: CGRect) -> CGRect {
        if layout.mode == .fullscreen {
            return videoRect.insetBy(dx: 8, dy: 8)
        }
        if layout.mode == .split {
            let gap: CGFloat = 18
            let x = min(outputRect.maxX - 24, videoRect.maxX + gap)
            let width = max(80, outputRect.maxX - x - 24)
            return CGRect(x: x, y: videoRect.minY, width: width, height: videoRect.height).integral
        }
        let side = min(videoRect.width, videoRect.height) * CGFloat(layout.size)
        let width = side * 1.55
        let height = side
        let margin: CGFloat = 24
        let x: CGFloat
        let y: CGFloat
        switch layout.anchor {
        case .bottomRight:
            x = videoRect.maxX - width - margin
            y = videoRect.minY + margin
        case .bottomLeft:
            x = videoRect.minX + margin
            y = videoRect.minY + margin
        case .topRight:
            x = videoRect.maxX - width - margin
            y = videoRect.maxY - height - margin
        case .topLeft:
            x = videoRect.minX + margin
            y = videoRect.maxY - height - margin
        case .center:
            x = videoRect.midX - width / 2
            y = videoRect.midY - height / 2
        }
        return CGRect(x: x, y: y, width: width, height: height).intersection(outputRect)
    }

    private func zoomState(at time: Double, zooms: [ZoomSegment], events: [InteractionEvent], settings: ProjectSettings) -> (scale: Double, centerX: Double, centerY: Double) {
        var bestScale = 1.0
        var weightedX = 0.0
        var weightedY = 0.0
        var totalWeight = 0.0
        let cursorPoint = CursorMotion.smoothedPosition(at: time, events: events, amount: settings.cursorSmoothingAmount)
        for zoom in zooms.sorted(by: { $0.start < $1.start }) {
            let automaticAttack = min(1.45, max(0.42, 0.6 + 0.55 * log(max(1, zoom.scale))))
            let attack = zoom.transitionIn > 0.01 ? min(3, max(0.05, zoom.transitionIn)) : automaticAttack
            let release = zoom.transitionOut > 0.01 ? min(3, max(0.05, zoom.transitionOut)) : automaticAttack
            guard time >= zoom.start && time <= zoom.end + release else { continue }
            var factor = 0.0
            if time < zoom.start + attack {
                factor = smoothstep((time - zoom.start) / attack)
            } else if time <= zoom.end {
                factor = 1
            } else {
                factor = 1 - smoothstep((time - zoom.end) / release)
            }
            guard factor > 0.001 else { continue }
            var centerX = zoom.centerX
            var centerY = zoom.centerY
            if zoom.followCursor {
                let followed = CursorMotion.followedCenter(
                    baseX: zoom.centerX,
                    baseY: zoom.centerY,
                    cursor: cursorPoint,
                    deadZone: zoom.followDeadZone,
                    scale: zoom.scale,
                    staysInRecording: zoom.staysInRecording
                )
                centerX = followed.x
                centerY = followed.y
            } else if zoom.staysInRecording, zoom.scale > 1.001 {
                let margin = min(0.5, 0.5 / max(1, zoom.scale))
                centerX = min(1 - margin, max(margin, centerX))
                centerY = min(1 - margin, max(margin, centerY))
            }
            let scale = 1 + (zoom.scale - 1) * factor
            if scale > bestScale { bestScale = scale }
            weightedX += centerX * factor
            weightedY += centerY * factor
            totalWeight += factor
        }
        guard totalWeight > 0.001, bestScale > 1.001 else { return (1, 0.5, 0.5) }
        return (bestScale, weightedX / totalWeight, weightedY / totalWeight)
    }

    private func smoothstep(_ x: Double) -> Double {
        let t = max(0, min(1, x))
        return t * t * (3 - 2 * t)
    }
}

private enum RenderBitmaps {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: CIImage] = [:]

    private static func cached(_ key: String, create: () -> CIImage?) -> CIImage? {
        lock.lock()
        if let image = cache[key] {
            lock.unlock()
            return image
        }
        lock.unlock()
        guard let image = create() else { return nil }
        lock.lock()
        cache[key] = image
        lock.unlock()
        return image
    }

    static func fileImage(path: String) -> CIImage? {
        cached("file-\(path)") {
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return CIImage(contentsOf: URL(fileURLWithPath: path))
        }
    }

    static func roundedMask(size: CGSize, radius: CGFloat) -> CIImage? {
        let key = "round-\(Int(size.width))x\(Int(size.height))-\(Int(radius))"
        return cached(key) {
            guard size.width > 0, size.height > 0 else { return nil }
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.addPath(path)
                context.fillPath()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func roundedOutline(size: CGSize, radius: CGFloat, lineWidth: CGFloat) -> CIImage? {
        let key = "outline-\(Int(size.width))x\(Int(size.height))-\(Int(radius))-\(Int(lineWidth))"
        return cached(key) {
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.88))
                context.setLineWidth(lineWidth)
                let inset = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
                let path = CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.addPath(path)
                context.strokePath()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func captionImage(text: String, fontSize: CGFloat) -> CIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = "caption-\(fontSize)-\(trimmed)"
        return cached(key) {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
                .strokeColor: NSColor.black.withAlphaComponent(0.5),
                .strokeWidth: -3
            ]
            let measured = (trimmed as NSString).size(withAttributes: attributes)
            let size = CGSize(width: ceil(measured.width) + 44, height: ceil(measured.height) + 28)
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                let pill = rect.insetBy(dx: 2, dy: 2)
                context.setFillColor(CGColor(gray: 0, alpha: 0.58))
                let path = CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil)
                context.addPath(path)
                context.fillPath()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                (trimmed as NSString).draw(at: NSPoint(x: 22, y: 14), withAttributes: attributes)
                NSGraphicsContext.restoreGraphicsState()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func titleCardImage(card: TitleCardSegment, outputWidth: CGFloat) -> CIImage? {
        let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = card.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let key = "title-card-\(card.template.rawValue)-\(Int(outputWidth))-\(card.size)-\(card.accentHex)-\(title)-\(subtitle)"
        return cached(key) {
            let scale = CGFloat(max(0.55, min(2.2, card.size)))
            let titleSize = max(22, outputWidth * 0.045 * scale)
            let subtitleSize = max(13, outputWidth * 0.019 * scale)
            let accent = ciColor(hex: card.accentHex)
            let accentCG = CGColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 1)
            let titleFont: NSFont
            switch card.template {
            case .bold, .intro: titleFont = NSFont.systemFont(ofSize: titleSize * (card.template == .bold ? 1.18 : 1.08), weight: .heavy)
            case .minimal: titleFont = NSFont.systemFont(ofSize: titleSize * 0.92, weight: .semibold)
            default: titleFont = NSFont.systemFont(ofSize: titleSize, weight: .bold)
            }
            let subtitleFont = NSFont.systemFont(ofSize: subtitleSize, weight: .medium)
            let titleColor: NSColor = .white
            let subtitleColor = NSColor(white: 0.88, alpha: 1)
            let titleAttributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: titleColor]
            let subtitleAttributes: [NSAttributedString.Key: Any] = [.font: subtitleFont, .foregroundColor: subtitleColor]
            let titleMeasured = (title as NSString).size(withAttributes: titleAttributes)
            let subtitleMeasured = subtitle.isEmpty ? .zero : (subtitle as NSString).size(withAttributes: subtitleAttributes)
            let horizontalPadding = titleSize * (card.template == .minimal ? 0.25 : 0.72)
            let verticalPadding = titleSize * (card.template == .minimal ? 0.18 : 0.48)
            let contentWidth = max(titleMeasured.width, subtitleMeasured.width)
            let width = ceil(min(outputWidth * 0.9, contentWidth + horizontalPadding * 2 + (card.template == .lowerThird ? titleSize * 0.32 : 0)))
            let contentHeight = titleMeasured.height + (subtitle.isEmpty ? 0 : subtitleMeasured.height + subtitleSize * 0.44)
            let height = ceil(contentHeight + verticalPadding * 2 + (card.template == .bold ? titleSize * 0.18 : 0))
            let rep = bitmap(size: CGSize(width: max(8, width), height: max(8, height)))
            draw(in: rep) { context, rect in
                let pill = rect.insetBy(dx: 2, dy: 2)
                let corner = min(22, pill.height * 0.22)
                switch card.template {
                case .glass:
                    context.setFillColor(CGColor(gray: 1, alpha: 0.16))
                    let path = CGPath(roundedRect: pill, cornerWidth: corner, cornerHeight: corner, transform: nil)
                    context.addPath(path); context.fillPath()
                    context.setStrokeColor(CGColor(gray: 1, alpha: 0.32)); context.setLineWidth(1.2)
                    context.addPath(path); context.strokePath()
                case .minimal:
                    context.setFillColor(CGColor(gray: 0, alpha: 0.2))
                    context.fill(CGRect(x: pill.minX, y: pill.minY, width: pill.width, height: max(3, titleSize * 0.08)))
                case .bold, .intro, .outro, .centered:
                    context.setFillColor(CGColor(red: 0.015, green: 0.02, blue: 0.05, alpha: card.template == .centered ? 0.76 : 0.86))
                    let path = CGPath(roundedRect: pill, cornerWidth: corner, cornerHeight: corner, transform: nil)
                    context.addPath(path); context.fillPath()
                    context.setStrokeColor(CGColor(gray: 1, alpha: 0.13)); context.setLineWidth(1)
                    context.addPath(path); context.strokePath()
                case .lowerThird:
                    context.setFillColor(CGColor(red: 0.015, green: 0.02, blue: 0.05, alpha: 0.82))
                    let path = CGPath(roundedRect: pill, cornerWidth: corner, cornerHeight: corner, transform: nil)
                    context.addPath(path); context.fillPath()
                    context.setFillColor(accentCG)
                    let bar = CGRect(x: pill.minX, y: pill.minY + corner * 0.35, width: max(5, titleSize * 0.13), height: pill.height - corner * 0.7)
                    context.fill(bar)
                }
                if card.template == .intro || card.template == .outro || card.template == .bold {
                    context.setStrokeColor(accentCG)
                    context.setLineWidth(max(3, titleSize * 0.07))
                    context.setLineCap(.round)
                    let lineWidth = min(pill.width * 0.32, titleMeasured.width * 0.68)
                    let lineX = pill.midX - lineWidth / 2
                    context.move(to: CGPoint(x: lineX, y: pill.minY + verticalPadding * 0.36))
                    context.addLine(to: CGPoint(x: lineX + lineWidth, y: pill.minY + verticalPadding * 0.36))
                    context.strokePath()
                }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                let titleX: CGFloat
                if card.template == .lowerThird {
                    titleX = pill.minX + horizontalPadding + titleSize * 0.18
                } else if card.template == .minimal {
                    titleX = pill.minX + horizontalPadding * 0.35
                } else {
                    titleX = pill.midX - titleMeasured.width / 2
                }
                var textY = pill.maxY - verticalPadding - titleMeasured.height
                (title as NSString).draw(at: NSPoint(x: titleX, y: textY), withAttributes: titleAttributes)
                if !subtitle.isEmpty {
                    textY -= subtitleMeasured.height + subtitleSize * 0.42
                    let subtitleX: CGFloat
                    if card.template == .lowerThird {
                        subtitleX = titleX
                    } else if card.template == .minimal {
                        subtitleX = titleX
                    } else {
                        subtitleX = pill.midX - subtitleMeasured.width / 2
                    }
                    (subtitle as NSString).draw(at: NSPoint(x: subtitleX, y: textY), withAttributes: subtitleAttributes)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func keyImage(text: String) -> CIImage? {
        let key = "keys-\(text)"
        return cached(key) {
            let font = NSFont.monospacedSystemFont(ofSize: 28, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let measured = (text as NSString).size(withAttributes: attributes)
            let size = CGSize(width: ceil(measured.width) + 34, height: ceil(measured.height) + 22)
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                context.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.1, alpha: 0.84))
                let path = CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 12, cornerHeight: 12, transform: nil)
                context.addPath(path)
                context.fillPath()
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
                context.setLineWidth(1)
                context.addPath(path)
                context.strokePath()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                (text as NSString).draw(at: NSPoint(x: 17, y: 11), withAttributes: attributes)
                NSGraphicsContext.restoreGraphicsState()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func cursorImage(style: CursorVisualStyle = .arrow) -> CIImage? {
        cached("cursor-\(style.rawValue)") {
            let size = CGSize(width: 32, height: 46)
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.setStrokeColor(CGColor(gray: 0, alpha: 0.85))
                context.setLineWidth(1.5)
                func strokePolyline(_ points: [CGPoint], close: Bool = false, fill: Bool = false) {
                    guard let first = points.first else { return }
                    context.move(to: first)
                    for point in points.dropFirst() { context.addLine(to: point) }
                    if close { context.closePath() }
                    if fill { context.drawPath(using: .fillStroke) } else { context.strokePath() }
                }
                switch style {
                case .arrow, .invertedArrow:
                    if style == .invertedArrow {
                        context.setFillColor(CGColor(gray: 0, alpha: 0.92))
                        context.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
                    }
                    context.move(to: CGPoint(x: 4, y: 42))
                    context.addLine(to: CGPoint(x: 4, y: 8))
                    context.addLine(to: CGPoint(x: 25, y: 27))
                    context.addLine(to: CGPoint(x: 16, y: 28))
                    context.addLine(to: CGPoint(x: 21, y: 42))
                    context.addLine(to: CGPoint(x: 16, y: 44))
                    context.addLine(to: CGPoint(x: 11, y: 30))
                    context.addLine(to: CGPoint(x: 4, y: 36))
                    context.closePath()
                    context.drawPath(using: .fillStroke)
                case .dot:
                    context.fillEllipse(in: CGRect(x: 5, y: 5, width: 22, height: 22))
                    context.strokeEllipse(in: CGRect(x: 5, y: 5, width: 22, height: 22))
                case .ring:
                    context.setLineWidth(5)
                    context.strokeEllipse(in: CGRect(x: 6, y: 6, width: 20, height: 20))
                    context.setLineWidth(1.5)
                    context.strokeEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24))
                case .crosshair:
                    context.setLineWidth(3)
                    context.move(to: CGPoint(x: 16, y: 3)); context.addLine(to: CGPoint(x: 16, y: 29))
                    context.move(to: CGPoint(x: 3, y: 16)); context.addLine(to: CGPoint(x: 29, y: 16))
                    context.strokePath()
                    context.strokeEllipse(in: CGRect(x: 8, y: 8, width: 16, height: 16))
                case .hand:
                    context.fillEllipse(in: CGRect(x: 6, y: 14, width: 19, height: 20))
                    for index in 0..<4 {
                        context.fill(CGRect(x: 5 + CGFloat(index) * 5, y: 3, width: 4, height: 18))
                    }
                    context.strokeEllipse(in: CGRect(x: 6, y: 14, width: 19, height: 20))
                case .beam:
                    context.fill(CGRect(x: rect.midX - 2, y: 4, width: 4, height: 38))
                    context.stroke(CGRect(x: rect.midX - 2, y: 4, width: 4, height: 38))
                case .touch:
                    context.setFillColor(CGColor(gray: 1, alpha: 0.32))
                    context.fillEllipse(in: CGRect(x: 3, y: 3, width: 26, height: 26))
                    context.setFillColor(CGColor(gray: 1, alpha: 1))
                    context.fillEllipse(in: CGRect(x: 11, y: 11, width: 10, height: 10))
                    context.strokeEllipse(in: CGRect(x: 3, y: 3, width: 26, height: 26))
                case .outlineArrow:
                    context.setFillColor(CGColor(gray: 1, alpha: 0.08))
                    context.setLineWidth(3)
                    context.move(to: CGPoint(x: 4, y: 42))
                    context.addLine(to: CGPoint(x: 4, y: 8))
                    context.addLine(to: CGPoint(x: 25, y: 27))
                    context.addLine(to: CGPoint(x: 16, y: 28))
                    context.addLine(to: CGPoint(x: 21, y: 42))
                    context.addLine(to: CGPoint(x: 16, y: 44))
                    context.addLine(to: CGPoint(x: 11, y: 30))
                    context.addLine(to: CGPoint(x: 4, y: 36))
                    context.closePath()
                    context.drawPath(using: .fillStroke)
                case .boldArrow:
                    context.move(to: CGPoint(x: 3, y: 44))
                    context.addLine(to: CGPoint(x: 3, y: 7))
                    context.addLine(to: CGPoint(x: 28, y: 28))
                    context.addLine(to: CGPoint(x: 18, y: 29))
                    context.addLine(to: CGPoint(x: 24, y: 44))
                    context.addLine(to: CGPoint(x: 16, y: 45))
                    context.addLine(to: CGPoint(x: 10, y: 31))
                    context.addLine(to: CGPoint(x: 3, y: 38))
                    context.closePath()
                    context.drawPath(using: .fillStroke)
                case .smallArrow:
                    context.move(to: CGPoint(x: 9, y: 36))
                    context.addLine(to: CGPoint(x: 9, y: 13))
                    context.addLine(to: CGPoint(x: 23, y: 26))
                    context.addLine(to: CGPoint(x: 17, y: 27))
                    context.addLine(to: CGPoint(x: 20, y: 37))
                    context.addLine(to: CGPoint(x: 16, y: 38))
                    context.addLine(to: CGPoint(x: 13, y: 28))
                    context.addLine(to: CGPoint(x: 9, y: 32))
                    context.closePath()
                    context.drawPath(using: .fillStroke)
                case .largeArrow:
                    context.setLineWidth(2)
                    context.move(to: CGPoint(x: 2, y: 45))
                    context.addLine(to: CGPoint(x: 2, y: 5))
                    context.addLine(to: CGPoint(x: 30, y: 29))
                    context.addLine(to: CGPoint(x: 19, y: 30))
                    context.addLine(to: CGPoint(x: 26, y: 45))
                    context.addLine(to: CGPoint(x: 17, y: 46))
                    context.addLine(to: CGPoint(x: 10, y: 32))
                    context.addLine(to: CGPoint(x: 2, y: 39))
                    context.closePath()
                    context.drawPath(using: .fillStroke)
                case .circle:
                    context.fillEllipse(in: CGRect(x: 3, y: 3, width: 26, height: 26))
                    context.strokeEllipse(in: CGRect(x: 3, y: 3, width: 26, height: 26))
                case .hollowDot:
                    context.setLineWidth(3)
                    context.strokeEllipse(in: CGRect(x: 5, y: 5, width: 22, height: 22))
                    context.fillEllipse(in: CGRect(x: 13, y: 13, width: 6, height: 6))
                case .target:
                    context.setLineWidth(2)
                    context.strokeEllipse(in: CGRect(x: 5, y: 5, width: 22, height: 22))
                    context.strokeEllipse(in: CGRect(x: 10, y: 10, width: 12, height: 12))
                    context.fillEllipse(in: CGRect(x: 14, y: 14, width: 4, height: 4))
                case .precision:
                    context.setLineWidth(1.4)
                    context.move(to: CGPoint(x: 16, y: 2)); context.addLine(to: CGPoint(x: 16, y: 30))
                    context.move(to: CGPoint(x: 2, y: 16)); context.addLine(to: CGPoint(x: 30, y: 16))
                    context.strokePath()
                    context.strokeEllipse(in: CGRect(x: 10, y: 10, width: 12, height: 12))
                case .pen:
                    context.move(to: CGPoint(x: 8, y: 8))
                    context.addLine(to: CGPoint(x: 24, y: 24))
                    context.addLine(to: CGPoint(x: 20, y: 31))
                    context.addLine(to: CGPoint(x: 4, y: 15))
                    context.closePath()
                    context.drawPath(using: .fillStroke)
                    context.setFillColor(CGColor(gray: 0, alpha: 0.9))
                    context.fill(CGRect(x: 5, y: 5, width: 7, height: 7))
                case .laser:
                    context.setFillColor(CGColor(red: 1, green: 0.05, blue: 0.08, alpha: 0.28))
                    context.fillEllipse(in: CGRect(x: 5, y: 5, width: 22, height: 22))
                    context.setFillColor(CGColor(red: 1, green: 0.05, blue: 0.08, alpha: 1))
                    context.fillEllipse(in: CGRect(x: 11, y: 11, width: 10, height: 10))
                    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
                    context.strokeEllipse(in: CGRect(x: 11, y: 11, width: 10, height: 10))
                case .pointerArrow:
                    strokePolyline([CGPoint(x: 6, y: 41), CGPoint(x: 6, y: 9), CGPoint(x: 24, y: 25), CGPoint(x: 16, y: 26), CGPoint(x: 20, y: 39), CGPoint(x: 16, y: 40), CGPoint(x: 12, y: 28), CGPoint(x: 6, y: 33)], close: true, fill: true)
                case .thinArrow:
                    context.setFillColor(CGColor(gray: 1, alpha: 0.05))
                    context.setLineWidth(2.4)
                    strokePolyline([CGPoint(x: 5, y: 41), CGPoint(x: 5, y: 9), CGPoint(x: 23, y: 26), CGPoint(x: 15, y: 27), CGPoint(x: 19, y: 39), CGPoint(x: 16, y: 40), CGPoint(x: 12, y: 29), CGPoint(x: 5, y: 34)], close: true, fill: true)
                case .curvedArrow:
                    context.setLineWidth(3.2)
                    context.move(to: CGPoint(x: 5, y: 36))
                    context.addQuadCurve(to: CGPoint(x: 22, y: 26), control: CGPoint(x: 6, y: 18))
                    context.strokePath()
                    strokePolyline([CGPoint(x: 24, y: 27), CGPoint(x: 15, y: 29), CGPoint(x: 20, y: 19)], close: true, fill: true)
                case .doubleArrow:
                    strokePolyline([CGPoint(x: 4, y: 39), CGPoint(x: 4, y: 15), CGPoint(x: 18, y: 28), CGPoint(x: 12, y: 29), CGPoint(x: 16, y: 39)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 15, y: 30), CGPoint(x: 15, y: 10), CGPoint(x: 28, y: 22), CGPoint(x: 22, y: 23), CGPoint(x: 25, y: 31)], close: true, fill: true)
                case .arrowDot:
                    strokePolyline([CGPoint(x: 5, y: 41), CGPoint(x: 5, y: 10), CGPoint(x: 23, y: 27), CGPoint(x: 15, y: 28), CGPoint(x: 19, y: 40)], close: true, fill: true)
                    context.fillEllipse(in: CGRect(x: 20, y: 3, width: 8, height: 8))
                    context.strokeEllipse(in: CGRect(x: 20, y: 3, width: 8, height: 8))
                case .arrowRing:
                    strokePolyline([CGPoint(x: 4, y: 40), CGPoint(x: 4, y: 10), CGPoint(x: 22, y: 27), CGPoint(x: 14, y: 28), CGPoint(x: 18, y: 40)], close: true, fill: true)
                    context.setLineWidth(2)
                    context.strokeEllipse(in: CGRect(x: 18, y: 3, width: 11, height: 11))
                case .pointerDot:
                    strokePolyline([CGPoint(x: 7, y: 39), CGPoint(x: 7, y: 12), CGPoint(x: 23, y: 27), CGPoint(x: 14, y: 29)], close: true, fill: true)
                    context.fillEllipse(in: CGRect(x: 8, y: 3, width: 12, height: 12))
                    context.strokeEllipse(in: CGRect(x: 8, y: 3, width: 12, height: 12))
                case .square:
                    context.fill(CGRect(x: 6, y: 6, width: 20, height: 20))
                    context.stroke(CGRect(x: 6, y: 6, width: 20, height: 20))
                case .diamond:
                    strokePolyline([CGPoint(x: 16, y: 4), CGPoint(x: 28, y: 16), CGPoint(x: 16, y: 28), CGPoint(x: 4, y: 16)], close: true, fill: true)
                case .triangle:
                    strokePolyline([CGPoint(x: 16, y: 5), CGPoint(x: 28, y: 27), CGPoint(x: 4, y: 27)], close: true, fill: true)
                case .hexagon:
                    strokePolyline([CGPoint(x: 11, y: 5), CGPoint(x: 21, y: 5), CGPoint(x: 28, y: 16), CGPoint(x: 21, y: 27), CGPoint(x: 11, y: 27), CGPoint(x: 4, y: 16)], close: true, fill: true)
                case .plus:
                    strokePolyline([CGPoint(x: 12, y: 5), CGPoint(x: 20, y: 5), CGPoint(x: 20, y: 12), CGPoint(x: 27, y: 12), CGPoint(x: 27, y: 20), CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 27), CGPoint(x: 12, y: 27), CGPoint(x: 12, y: 20), CGPoint(x: 5, y: 20), CGPoint(x: 5, y: 12), CGPoint(x: 12, y: 12)], close: true, fill: true)
                case .minus:
                    context.fill(CGRect(x: 5, y: 12, width: 22, height: 8))
                    context.stroke(CGRect(x: 5, y: 12, width: 22, height: 8))
                case .move:
                    context.setLineWidth(2.5)
                    strokePolyline([CGPoint(x: 16, y: 3), CGPoint(x: 16, y: 29)])
                    strokePolyline([CGPoint(x: 3, y: 16), CGPoint(x: 29, y: 16)])
                    strokePolyline([CGPoint(x: 16, y: 3), CGPoint(x: 11, y: 8), CGPoint(x: 21, y: 8), CGPoint(x: 16, y: 3)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 16, y: 29), CGPoint(x: 11, y: 24), CGPoint(x: 21, y: 24), CGPoint(x: 16, y: 29)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 3, y: 16), CGPoint(x: 8, y: 11), CGPoint(x: 8, y: 21), CGPoint(x: 3, y: 16)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 29, y: 16), CGPoint(x: 24, y: 11), CGPoint(x: 24, y: 21), CGPoint(x: 29, y: 16)], close: true, fill: true)
                case .resizeHorizontal:
                    context.setLineWidth(3)
                    strokePolyline([CGPoint(x: 4, y: 16), CGPoint(x: 28, y: 16)])
                    strokePolyline([CGPoint(x: 4, y: 16), CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 22), CGPoint(x: 4, y: 16)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 28, y: 16), CGPoint(x: 22, y: 10), CGPoint(x: 22, y: 22), CGPoint(x: 28, y: 16)], close: true, fill: true)
                case .resizeVertical:
                    context.setLineWidth(3)
                    strokePolyline([CGPoint(x: 16, y: 4), CGPoint(x: 16, y: 28)])
                    strokePolyline([CGPoint(x: 16, y: 4), CGPoint(x: 10, y: 10), CGPoint(x: 22, y: 10), CGPoint(x: 16, y: 4)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 16, y: 28), CGPoint(x: 10, y: 22), CGPoint(x: 22, y: 22), CGPoint(x: 16, y: 28)], close: true, fill: true)
                case .resizeDiagonal:
                    context.setLineWidth(3)
                    strokePolyline([CGPoint(x: 6, y: 26), CGPoint(x: 26, y: 6)])
                    strokePolyline([CGPoint(x: 6, y: 26), CGPoint(x: 8, y: 18), CGPoint(x: 15, y: 24), CGPoint(x: 6, y: 26)], close: true, fill: true)
                    strokePolyline([CGPoint(x: 26, y: 6), CGPoint(x: 24, y: 14), CGPoint(x: 17, y: 8), CGPoint(x: 26, y: 6)], close: true, fill: true)
                case .magnifier:
                    context.setLineWidth(3)
                    context.strokeEllipse(in: CGRect(x: 4, y: 12, width: 17, height: 17))
                    context.setFillColor(CGColor(gray: 1, alpha: 0.12))
                    context.fillEllipse(in: CGRect(x: 4, y: 12, width: 17, height: 17))
                    strokePolyline([CGPoint(x: 18, y: 15), CGPoint(x: 28, y: 5)])
                case .brush:
                    strokePolyline([CGPoint(x: 8, y: 30), CGPoint(x: 21, y: 15), CGPoint(x: 27, y: 21), CGPoint(x: 14, y: 36), CGPoint(x: 8, y: 30)], close: true, fill: true)
                    context.setFillColor(CGColor(gray: 0, alpha: 0.9))
                    strokePolyline([CGPoint(x: 8, y: 30), CGPoint(x: 4, y: 39), CGPoint(x: 14, y: 36)], close: true, fill: true)
                case .pencil:
                    strokePolyline([CGPoint(x: 7, y: 33), CGPoint(x: 20, y: 15), CGPoint(x: 27, y: 21), CGPoint(x: 14, y: 39), CGPoint(x: 7, y: 33)], close: true, fill: true)
                    context.setFillColor(CGColor(gray: 0, alpha: 0.9))
                    strokePolyline([CGPoint(x: 7, y: 33), CGPoint(x: 4, y: 43), CGPoint(x: 14, y: 39)], close: true, fill: true)
                case .highlighter:
                    context.setFillColor(CGColor(gray: 1, alpha: 0.45))
                    strokePolyline([CGPoint(x: 6, y: 27), CGPoint(x: 20, y: 12), CGPoint(x: 28, y: 19), CGPoint(x: 14, y: 35), CGPoint(x: 6, y: 27)], close: true, fill: true)
                    context.setFillColor(CGColor(gray: 1, alpha: 1))
                    context.fill(CGRect(x: 4, y: 26, width: 7, height: 8))
                case .scissors:
                    context.setLineWidth(2)
                    context.strokeEllipse(in: CGRect(x: 4, y: 4, width: 8, height: 8))
                    context.strokeEllipse(in: CGRect(x: 14, y: 4, width: 8, height: 8))
                    strokePolyline([CGPoint(x: 9, y: 12), CGPoint(x: 23, y: 33)])
                    strokePolyline([CGPoint(x: 18, y: 12), CGPoint(x: 7, y: 33)])
                }
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func cursorHotspot(style: CursorVisualStyle) -> CGPoint {
        // Hotspots are expressed in the unscaled 32×46 vector-cursor coordinate space.
        // Arrow-like styles anchor at their tip; utility/shape styles anchor at their
        // logical center. Keeping this explicit prevents large or rotated cursors from
        // drifting away from the recorded click point.
        switch style {
        case .arrow, .invertedArrow, .outlineArrow, .boldArrow, .largeArrow:
            return CGPoint(x: 4, y: 42)
        case .smallArrow:
            return CGPoint(x: 9, y: 36)
        case .pointerArrow:
            return CGPoint(x: 6, y: 41)
        case .thinArrow, .arrowDot, .arrowRing:
            return CGPoint(x: 5, y: 41)
        case .pointerDot:
            return CGPoint(x: 7, y: 39)
        case .doubleArrow:
            return CGPoint(x: 4, y: 39)
        case .curvedArrow:
            return CGPoint(x: 22, y: 24)
        case .pen, .pencil:
            return CGPoint(x: 4, y: 43)
        case .brush:
            return CGPoint(x: 4, y: 39)
        case .highlighter:
            return CGPoint(x: 5, y: 31)
        case .magnifier:
            return CGPoint(x: 12, y: 20)
        case .scissors:
            return CGPoint(x: 13, y: 22)
        case .beam:
            return CGPoint(x: 16, y: 23)
        case .hand:
            return CGPoint(x: 16, y: 20)
        default:
            return CGPoint(x: 16, y: 16)
        }
    }

    static func customCursorImage(path: String) -> CIImage? {
        cached("custom-cursor-\(path)") {
            guard let source = fileImage(path: path), source.extent.height > 0 else { return nil }
            // Normalize custom cursor artwork to the same 46 px height as the built-in
            // vector cursors. Project/session scale is applied later, so a custom PNG
            // behaves predictably regardless of the source asset's pixel dimensions.
            let scale = 46 / source.extent.height
            return source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
    }

    static func clickRing(progress: CGFloat) -> CIImage? {
        clickEffect(progress: progress, style: "ripple", colorHex: "#FFFFFF")
    }

    static func clickEffect(progress: CGFloat, style: String, colorHex: String) -> CIImage? {
        let clamped = max(0, min(1, progress))
        let normalizedStyle = style.lowercased()
        let key = "click-\(normalizedStyle)-\(colorHex)-\(Int(clamped * 24))"
        return cached(key) {
            let color = ciColor(hex: colorHex)
            let r = max(0, min(1, color.red))
            let g = max(0, min(1, color.green))
            let b = max(0, min(1, color.blue))
            let cgColor = { (alpha: CGFloat) in CGColor(red: r, green: g, blue: b, alpha: max(0, min(1, alpha))) }
            let side: CGFloat
            switch normalizedStyle {
            case "pulse": side = 78
            case "press": side = 52
            case "ring": side = 96
            case "burst": side = 110
            case "glow": side = 110
            case "square": side = 92
            case "double": side = 110
            case "spark": side = 96
            default: side = CGFloat(36 + clamped * 58)
            }
            let rep = bitmap(size: CGSize(width: side, height: side))
            draw(in: rep) { context, rect in
                let alpha = max(0, 1 - clamped)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                switch normalizedStyle {
                case "pulse":
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(5)
                    let inset = 8 + sin(clamped * .pi) * 10
                    context.strokeEllipse(in: rect.insetBy(dx: inset, dy: inset))
                    context.setFillColor(cgColor(alpha * 0.16))
                    context.fillEllipse(in: rect.insetBy(dx: inset + 5, dy: inset + 5))
                case "press":
                    let dotInset = rect.width * (0.2 + clamped * 0.16)
                    context.setFillColor(cgColor(alpha * 0.72))
                    context.fillEllipse(in: rect.insetBy(dx: dotInset, dy: dotInset))
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(2.5)
                    context.strokeEllipse(in: rect.insetBy(dx: 6, dy: 6))
                case "ring":
                    let inset = 7 + clamped * 30
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(6 - clamped * 3.5)
                    context.strokeEllipse(in: rect.insetBy(dx: inset, dy: inset))
                    context.setStrokeColor(cgColor(alpha * 0.42))
                    context.setLineWidth(2)
                    context.strokeEllipse(in: rect.insetBy(dx: inset * 0.62, dy: inset * 0.62))
                case "burst":
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(4)
                    context.setLineCap(.round)
                    for index in 0..<10 {
                        let angle = CGFloat(index) / 10 * .pi * 2
                        let inner = rect.width * (0.14 + clamped * 0.1)
                        let outer = rect.width * (0.25 + clamped * 0.23)
                        context.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                        context.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                    }
                    context.strokePath()
                    context.setFillColor(cgColor(alpha * 0.34))
                    context.fillEllipse(in: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16))
                case "glow":
                    // Concentric translucent fills create a resolution-independent glow
                    // without invoking a blur filter inside every frame composition.
                    let layers: [(CGFloat, CGFloat)] = [(0.46, 0.13), (0.34, 0.22), (0.22, 0.34)]
                    for (fraction, layerAlpha) in layers {
                        let radius = rect.width * fraction * (0.62 + clamped * 0.62)
                        context.setFillColor(cgColor(alpha * layerAlpha))
                        context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                    }
                    context.setStrokeColor(cgColor(alpha * 0.72))
                    context.setLineWidth(2)
                    let ringRadius = rect.width * (0.16 + clamped * 0.24)
                    context.strokeEllipse(in: CGRect(x: center.x - ringRadius, y: center.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2))
                case "square":
                    let inset = 9 + clamped * 27
                    let shape = rect.insetBy(dx: inset, dy: inset)
                    let path = CGPath(roundedRect: shape, cornerWidth: shape.width * 0.18, cornerHeight: shape.height * 0.18, transform: nil)
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(5 - clamped * 2.5)
                    context.addPath(path)
                    context.strokePath()
                    context.setFillColor(cgColor(alpha * 0.1))
                    context.addPath(path)
                    context.fillPath()
                case "double":
                    for (lag, widthScale) in [(CGFloat(0), CGFloat(1)), (CGFloat(0.22), CGFloat(0.62))] {
                        let local = max(0, min(1, clamped + lag))
                        let inset = 8 + local * 33
                        context.setStrokeColor(cgColor(alpha * widthScale))
                        context.setLineWidth(4.5 * widthScale)
                        context.strokeEllipse(in: rect.insetBy(dx: inset, dy: inset))
                    }
                case "spark":
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(3.6)
                    context.setLineCap(.round)
                    for index in 0..<8 {
                        let angle = CGFloat(index) / 8 * .pi * 2 + .pi / 8
                        let inner = rect.width * 0.1
                        let outer = rect.width * (0.22 + clamped * 0.24)
                        context.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                        context.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                    }
                    context.strokePath()
                    context.setFillColor(cgColor(alpha * 0.82))
                    let dot = 6 + sin(clamped * .pi) * 7
                    context.fillEllipse(in: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot))
                default:
                    context.setStrokeColor(cgColor(alpha))
                    context.setLineWidth(4)
                    context.strokeEllipse(in: rect.insetBy(dx: 4, dy: 4))
                    context.setFillColor(cgColor(alpha * 0.08))
                    context.fillEllipse(in: rect.insetBy(dx: 7, dy: 7))
                }
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func shapeImage(bounds: CGSize, kind: AnnotationKind, color: CIColor, thickness: CGFloat) -> CIImage? {
        cached("shape-\(kind.rawValue)-\(Int(bounds.width))x\(Int(bounds.height))-\(thickness)-\(color.red)-\(color.green)-\(color.blue)") {
            let size = CGSize(width: max(4, bounds.width), height: max(4, bounds.height))
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                let inset = max(2, thickness / 2 + 1)
                let shapeRect = rect.insetBy(dx: inset, dy: inset)
                context.setStrokeColor(CGColor(red: color.red, green: color.green, blue: color.blue, alpha: 1))
                context.setFillColor(CGColor(red: color.red, green: color.green, blue: color.blue, alpha: 0.13))
                context.setLineWidth(max(1, thickness))
                if kind == .ellipse {
                    context.fillEllipse(in: shapeRect)
                    context.strokeEllipse(in: shapeRect)
                } else {
                    let path = CGPath(roundedRect: shapeRect, cornerWidth: min(12, shapeRect.width / 5), cornerHeight: min(12, shapeRect.height / 5), transform: nil)
                    context.addPath(path)
                    context.drawPath(using: .fillStroke)
                }
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func lineImage(bounds: CGRect, start: CGPoint, end: CGPoint, color: CIColor, thickness: CGFloat) -> CIImage? {
        let size = CGSize(width: max(4, bounds.width), height: max(4, bounds.height))
        let rep = bitmap(size: size)
        draw(in: rep) { context, _ in
            context.setStrokeColor(CGColor(red: color.red, green: color.green, blue: color.blue, alpha: 1))
            context.setLineWidth(max(1, thickness))
            context.setLineCap(.round)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        }
        return rep.flatMap { CIImage(bitmapImageRep: $0) }
    }

    static func polylineImage(bounds: CGRect, points: [CGPoint], color: CIColor, thickness: CGFloat) -> CIImage? {
        guard points.count > 1 else { return nil }
        let size = CGSize(width: max(4, bounds.width), height: max(4, bounds.height))
        let rep = bitmap(size: size)
        draw(in: rep) { context, _ in
            context.setStrokeColor(CGColor(red: color.red, green: color.green, blue: color.blue, alpha: 1))
            context.setLineWidth(max(1, thickness))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: points[0])
            for point in points.dropFirst() {
                context.addLine(to: point)
            }
            context.strokePath()
        }
        return rep.flatMap { CIImage(bitmapImageRep: $0) }
    }

    static func annotationTextImage(text: String, fontSize: CGFloat, style: AnnotationVisualStyle) -> CIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = "annotation-text-\(style.rawValue)-\(Int(fontSize))-\(trimmed)"
        return cached(key) {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let foreground: NSColor
            let background: CGColor
            switch style {
            case .dark:
                foreground = .white
                background = CGColor(red: 0.03, green: 0.04, blue: 0.07, alpha: 0.88)
            case .light:
                foreground = NSColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1)
                background = CGColor(red: 1, green: 1, blue: 1, alpha: 0.92)
            case .accent:
                // The Amulet accent is inverse white rather than the legacy
                // editor blue; explicit `.blue` remains available as a creative
                // annotation color.
                foreground = .black
                background = CGColor(red: 1, green: 1, blue: 1, alpha: 0.94)
            case .blue:
                foreground = .white
                background = CGColor(red: 0.02, green: 0.52, blue: 0.96, alpha: 0.94)
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground]
            let measured = (trimmed as NSString).size(withAttributes: attributes)
            let size = CGSize(width: ceil(measured.width) + fontSize * 1.1, height: ceil(measured.height) + fontSize * 0.72)
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                let pill = rect.insetBy(dx: 2, dy: 2)
                context.setFillColor(background)
                let path = CGPath(roundedRect: pill, cornerWidth: min(14, pill.height / 2), cornerHeight: min(14, pill.height / 2), transform: nil)
                context.addPath(path)
                context.fillPath()
                context.setStrokeColor(CGColor(gray: 1, alpha: style == .light ? 0.1 : 0.22))
                context.setLineWidth(1)
                context.addPath(path)
                context.strokePath()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                (trimmed as NSString).draw(at: NSPoint(x: fontSize * 0.55, y: fontSize * 0.34), withAttributes: attributes)
                NSGraphicsContext.restoreGraphicsState()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func arrowImage(bounds: CGRect, start: CGPoint, end: CGPoint, color: CIColor, thickness: CGFloat) -> CIImage? {
        let key = "arrow-\(Int(bounds.width))x\(Int(bounds.height))-\(Int(start.x))-\(Int(start.y))-\(Int(end.x))-\(Int(end.y))-\(Int(thickness))-\(Int(color.red * 255))-\(Int(color.green * 255))-\(Int(color.blue * 255))"
        return cached(key) {
            let rep = bitmap(size: bounds.size)
            draw(in: rep) { context, _ in
                let r = max(0, min(1, color.red))
                let g = max(0, min(1, color.green))
                let b = max(0, min(1, color.blue))
                context.setStrokeColor(CGColor(red: r, green: g, blue: b, alpha: 0.96))
                context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 0.96))
                context.setLineWidth(thickness)
                context.setLineCap(.round)
                let dx = end.x - start.x
                let dy = end.y - start.y
                let angle = atan2(dy, dx)
                let headLength = max(14, thickness * 3.2)
                let lineEnd = CGPoint(
                    x: end.x - cos(angle) * headLength * 0.35,
                    y: end.y - sin(angle) * headLength * 0.35
                )
                context.move(to: start)
                context.addLine(to: lineEnd)
                context.strokePath()
                let spread = CGFloat.pi / 7
                context.move(to: end)
                context.addLine(to: CGPoint(x: end.x - cos(angle - spread) * headLength, y: end.y - sin(angle - spread) * headLength))
                context.addLine(to: CGPoint(x: end.x - cos(angle + spread) * headLength, y: end.y - sin(angle + spread) * headLength))
                context.closePath()
                context.fillPath()
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    private static func bitmap(size: CGSize) -> NSBitmapImageRep? {
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(size.width)),
            pixelsHigh: Int(ceil(size.height)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
    }

    private static func draw(in rep: NSBitmapImageRep?, block: (CGContext, CGRect) -> Void) {
        guard let rep,
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return }
        context.clear(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        block(context, CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        let dx = x - other.x
        let dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

func ciColor(hex: String) -> CIColor {
    var cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    if cleaned.count == 3 {
        cleaned = cleaned.map { "\($0)\($0)" }.joined()
    }
    var value: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&value)
    return CIColor(
        red: CGFloat((value & 0xff0000) >> 16) / 255,
        green: CGFloat((value & 0x00ff00) >> 8) / 255,
        blue: CGFloat(value & 0x0000ff) / 255,
        alpha: 1
    )
}
