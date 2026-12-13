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
    var screenTrackID: CMPersistentTrackID
    var cameraTrackID: CMPersistentTrackID?
    var zooms: [ZoomSegment]
    var cameraLayouts: [CameraLayout]
    var masks: [MaskSegment]
    var captions: [CaptionSegment]
    var shortcuts: [ShortcutOverlay]
    var cursorSegments: [CursorSegment]
    var interactionEvents: [InteractionEvent]
    var clips: [TimelineClip]
    var settings: ProjectSettings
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

    var sourcePixelBufferAttributes: [String : Any]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]

    var requiredPixelBufferAttributesForRenderContext: [String : Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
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
                guard let screenBuffer = request.sourceFrame(byTrackID: request.sourceTrackIDs.first?.int32Value ?? model.screenTrackID) else {
                    throw StudioError.exportFailed("The screen frame was unavailable.")
                }
                let time = max(0, request.compositionTime.seconds)
                var cameraImage: CIImage?
                if let cameraTrackID = model.cameraTrackID,
                   let cameraBuffer = request.sourceFrame(byTrackID: cameraTrackID) {
                    cameraImage = CIImage(cvPixelBuffer: cameraBuffer)
                }

                let image = renderFrame(
                    screen: CIImage(cvPixelBuffer: screenBuffer),
                    camera: cameraImage,
                    at: time,
                    model: model
                )
                guard let output = try request.renderContext.newPixelBuffer() else {
                    throw StudioError.exportFailed("Could not allocate an output frame.")
                }
                ciContext.render(image, to: output, bounds: CGRect(origin: .zero, size: model.outputSize), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                request.finish(withComposedVideoFrame: output)
            } catch {
                request.finish(with: error)
            }
        }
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
        var canvas = backgroundImage(model: model, rect: outputRect)

        if model.settings.shadow > 0.01,
           let shadowMask = RenderBitmaps.roundedMask(size: model.videoRect.size, radius: CGFloat(model.settings.cornerRadius)) {
            let shadowColor = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: model.settings.shadow)).cropped(to: shadowMask.extent)
            let shadow = shadowColor
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: shadowMask])
                .applyingGaussianBlur(sigma: 22)
                .transformed(by: CGAffineTransform(translationX: model.videoRect.minX, y: model.videoRect.minY - 16))
            canvas = shadow.composited(over: canvas)
        }

        let zoom = zoomState(at: time, zooms: model.zooms)
        let fitted = fit(image: screen, in: model.videoRect)
        let gradedSource = ColorLUT.apply(to: fitted, path: model.settings.colorLUTPath)
        let maskedSource = applyMasks(to: gradedSource, at: time, model: model)
        var videoImage = applyZoom(maskedSource, rect: model.videoRect, zoom: zoom)
        if model.settings.motionBlur {
            let before = zoomState(at: max(0, time - 0.045), zooms: model.zooms)
            let after = zoomState(at: time + 0.045, zooms: model.zooms)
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
        if let frame = deviceFrameImage(style: model.settings.deviceFrame, videoRect: model.videoRect) {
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
            canvas = renderInteractionCursor(at: time, model: model).composited(over: canvas)
        }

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

        return canvas.cropped(to: outputRect)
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
        }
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
        var tx = rect.midX - focusX * scale
        var ty = rect.midY - focusY * scale
        let left = rect.minX * scale + tx
        let right = rect.maxX * scale + tx
        if left > rect.minX { tx -= left - rect.minX }
        if right < rect.maxX { tx += rect.maxX - right }
        let top = rect.minY * scale + ty
        let bottom = rect.maxY * scale + ty
        if top > rect.minY { ty -= top - rect.minY }
        if bottom < rect.maxY { ty += rect.maxY - bottom }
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

    private func applyMasks(to video: CIImage, at time: Double, model: StudioRenderModel) -> CIImage {
        var output = video
        for mask in model.masks where time >= mask.start && time <= mask.end {
            let rect = CGRect(
                x: model.videoRect.minX + model.videoRect.width * CGFloat(mask.x),
                y: model.videoRect.minY + model.videoRect.height * (1 - CGFloat(mask.y) - CGFloat(mask.height)),
                width: model.videoRect.width * CGFloat(mask.width),
                height: model.videoRect.height * CGFloat(mask.height)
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

    private func renderInteractionCursor(at time: Double, model: StudioRenderModel) -> CIImage {
        let playbackEvents = model.interactionEvents.compactMap { event -> InteractionEvent? in
            guard let playbackTime = TimelineMapper.playbackTime(forSourceTime: event.time, in: model.clips) else { return nil }
            var copy = event
            copy.time = playbackTime
            return copy
        }
        let positionEvents = playbackEvents
            .filter { $0.type == .mouseMove || $0.type == .click || $0.type == .mouseDown || $0.type == .mouseUp }
            .sorted { $0.time < $1.time }
        let activeCursorSegment = model.cursorSegments.filter { time >= $0.start && time <= $0.end }.sorted { $0.start < $1.start }.last
        if activeCursorSegment?.hidden == true {
            return CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: model.outputSize))
        }
        guard let cursor = RenderBitmaps.cursorImage(style: activeCursorSegment?.style ?? .arrow),
              let latest = positionEvents.filter({ $0.time <= time }).last
        else { return CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: model.outputSize)) }

        var cursorX = latest.x
        var cursorY = latest.y
        if model.settings.cursorSmoothing,
           let next = positionEvents.first(where: { $0.time > time }) {
            let span = max(0.001, next.time - latest.time)
            let raw = max(0, min(1, (time - latest.time) / span))
            let eased = raw * raw * (3 - 2 * raw)
            cursorX = latest.x + (next.x - latest.x) * eased
            cursorY = latest.y + (next.y - latest.y) * eased
        }

        let zoom = zoomState(at: time, zooms: model.zooms)
        let transform = zoomTransform(rect: model.videoRect, zoom: zoom)
        let sourcePoint = CGPoint(
            x: model.videoRect.minX + model.videoRect.width * CGFloat(cursorX),
            y: model.videoRect.minY + model.videoRect.height * (1 - CGFloat(cursorY))
        ).applying(transform)
        let x = sourcePoint.x
        let y = sourcePoint.y
        var transformedCursor = cursor
        let cursorScale = CGFloat(activeCursorSegment?.scale ?? 1)
        if cursorScale != 1 {
            transformedCursor = transformedCursor.transformed(by: CGAffineTransform(scaleX: cursorScale, y: cursorScale))
        }
        let rotation = CGFloat(activeCursorSegment?.rotation ?? 0) * .pi / 180
        if rotation != 0 {
            transformedCursor = transformedCursor.transformed(by: CGAffineTransform(rotationAngle: rotation))
        }
        var layer = transformedCursor.transformed(by: CGAffineTransform(translationX: x - 3, y: y - transformedCursor.extent.height + 4))

        if model.settings.clickEffects,
           let click = playbackEvents.filter({ $0.type == .click && time >= $0.time && time <= $0.time + 0.55 }).last,
           let ring = RenderBitmaps.clickRing(progress: CGFloat((time - click.time) / 0.55)) {
            let ringPoint = CGPoint(
                x: model.videoRect.minX + model.videoRect.width * CGFloat(click.x),
                y: model.videoRect.minY + model.videoRect.height * (1 - CGFloat(click.y))
            ).applying(transform)
            let ringX = ringPoint.x - ring.extent.width / 2
            let ringY = ringPoint.y - ring.extent.height / 2
            layer = ring.transformed(by: CGAffineTransform(translationX: ringX, y: ringY)).composited(over: layer)
        }
        return layer
    }

    private func activeCameraLayout(at time: Double, layouts: [CameraLayout]) -> CameraLayout? {
        layouts.filter { time >= $0.start && time <= $0.end }.sorted { $0.start < $1.start }.last
    }

    private func activeCaption(at time: Double, captions: [CaptionSegment]) -> CaptionSegment? {
        captions.filter { time >= $0.start && time <= $0.end }.sorted { $0.start < $1.start }.last
    }

    private func activeShortcut(at time: Double, shortcuts: [ShortcutOverlay], events: [InteractionEvent], clips: [TimelineClip]) -> String? {
        if let overlay = shortcuts.filter({ time >= $0.start && time <= $0.end }).sorted(by: { $0.start < $1.start }).last {
            return overlay.keys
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

    private func zoomState(at time: Double, zooms: [ZoomSegment]) -> (scale: Double, centerX: Double, centerY: Double) {
        var result = (scale: 1.0, centerX: 0.5, centerY: 0.5)
        for zoom in zooms.sorted(by: { $0.start < $1.start }) where time >= zoom.start - 0.4 && time <= zoom.end + 0.4 {
            let attack = min(0.38, max(0.08, (zoom.end - zoom.start) / 3))
            let release = attack
            var factor = 0.0
            if time < zoom.start {
                factor = smoothstep((time - (zoom.start - attack)) / attack)
            } else if time < zoom.start + attack {
                factor = smoothstep((time - zoom.start) / attack)
            } else if time < zoom.end - release {
                factor = 1
            } else if time <= zoom.end {
                factor = 1 - smoothstep((time - (zoom.end - release)) / release)
            } else {
                factor = max(0, 1 - smoothstep((time - zoom.end) / release))
            }
            let scale = 1 + (zoom.scale - 1) * factor
            if scale > result.scale {
                result = (scale, zoom.centerX, zoom.centerY)
            }
        }
        return result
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
                switch style {
                case .arrow:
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
                case .hand:
                    context.fillEllipse(in: CGRect(x: 6, y: 14, width: 19, height: 20))
                    for index in 0..<4 {
                        context.fill(CGRect(x: 5 + CGFloat(index) * 5, y: 3, width: 4, height: 18))
                    }
                    context.strokeEllipse(in: CGRect(x: 6, y: 14, width: 19, height: 20))
                case .beam:
                    context.fill(CGRect(x: rect.midX - 2, y: 4, width: 4, height: 38))
                    context.stroke(CGRect(x: rect.midX - 2, y: 4, width: 4, height: 38))
                }
            }
            return rep.flatMap { CIImage(bitmapImageRep: $0) }
        }
    }

    static func clickRing(progress: CGFloat) -> CIImage? {
        let clamped = max(0, min(1, progress))
        let key = "ring-\(Int(clamped * 20))"
        return cached(key) {
            let side = CGFloat(36 + clamped * 50)
            let size = CGSize(width: side, height: side)
            let rep = bitmap(size: size)
            draw(in: rep) { context, rect in
                context.setStrokeColor(CGColor(red: 0.36, green: 0.52, blue: 1, alpha: 1 - clamped))
                context.setLineWidth(4)
                context.strokeEllipse(in: rect.insetBy(dx: 4, dy: 4))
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
