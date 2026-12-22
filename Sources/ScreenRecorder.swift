import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import CoreGraphics

final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private func captureDebugLog(_ message: String) {
        if ProcessInfo.processInfo.environment["OPENSTUDIO_CAPTURE_DEBUG"] != nil {
            FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        }
    }
    private let outputQueue = DispatchQueue(label: "openstudio.capture", qos: .userInitiated)
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var cameraInput: AVAssetWriterInput?
    private var cameraPixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var captureSession: AVCaptureSession?
    private var outputURL: URL?
    private(set) var currentOutputURL: URL?
    private var configurationCrop = CGRect.null
    private var started = false
    private var sessionStartTime: CMTime?
    private(set) var captureStartUptime: CFTimeInterval?
    private(set) var isPaused = false
    private var pauseWallStart: CFAbsoluteTime?
    private var totalPausedDuration = 0.0
    private var lastResumeSystemTime: CFTimeInterval?
    private var lastMediaPresentationTimes: [ObjectIdentifier: CMTime] = [:]
    private var pushToTalkEnabled = false
    private var pushToTalkKeyCode: Double = 61
    /// ScreenCaptureKit can terminate a stream independently of the user (for
    /// example when the captured display/window disappears or privacy state
    /// changes). Surface that failure instead of silently recording nothing.
    var onStopWithError: (@Sendable (Error) -> Void)?

    private func systemUptime() -> CFTimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return CFTimeInterval(mach_absolute_time()) * CFTimeInterval(info.numer) / CFTimeInterval(info.denom) / 1_000_000_000
    }

    func start(recordMicrophone: Bool = true, recordCamera: Bool = false, recordSystemAudio: Bool = true, mode: RecordingCaptureMode = .display, displayID: UInt32 = 0, windowID: UInt32 = 0, area: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), showSystemCursor: Bool = true, hideDesktopContent: Bool = false, includeOwnEditorWindow: Bool = false, microphoneDeviceID: String? = nil, cameraDeviceID: String? = nil, frameRate: Double = 60, resolutionScale: Double = 1, codec: String = "h264", quality: Double = 0.85, pushToTalkEnabled: Bool = false, pushToTalkKeyCode: Double = 61) async throws {
        stopStaleWriter()
        isPaused = false
        pauseWallStart = nil
        totalPausedDuration = 0
        lastResumeSystemTime = nil
        captureStartUptime = nil
        lastMediaPresentationTimes = [:]
        self.pushToTalkEnabled = pushToTalkEnabled
        self.pushToTalkKeyCode = pushToTalkKeyCode
        captureDebugLog("capture: fetching content")
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        captureDebugLog("capture: fetched content")
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else { throw StudioError.noDisplay }
        // Drawing overlays and floating recording controls are presenter feedback, not
        // content. Capture-time annotations are converted to editable timeline data instead.
        var ownWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier }
        if hideDesktopContent {
            let desktopWindows = content.windows.filter { window in
                window.owningApplication?.bundleIdentifier == "com.apple.finder" &&
                (window.title ?? "").isEmpty &&
                window.frame.width >= CGFloat(display.width) * 0.9 &&
                window.frame.height >= CGFloat(display.height) * 0.9
            }
            ownWindows.append(contentsOf: desktopWindows)
        }

        var excludedApplications = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        if hideDesktopContent {
            // Application-based exclusion remains correct for overlay windows created after
            // capture starts. Finder is included only for the explicit hide-desktop mode.
            excludedApplications.append(contentsOf: content.applications.filter { $0.bundleIdentifier == "com.apple.finder" })
        }
        // Application exclusion is still required for floating overlays that may be created
        // after capture starts. When the user explicitly keeps the editor visible, exempt
        // only the titled main editor window; controls/overlay panels remain excluded.
        let exceptedWindows = includeOwnEditorWindow ? ownWindows.filter { ($0.title ?? "").contains("OpenStudio Native") } : []
        let filter: SCContentFilter
        var pixelWidth = max(display.width, 2)
        var pixelHeight = max(display.height, 2)
        switch mode {
        case .display:
            if excludedApplications.isEmpty {
                filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            } else {
                filter = SCContentFilter(display: display, excludingApplications: excludedApplications, exceptingWindows: exceptedWindows)
            }
        case .window:
            guard let window = content.windows.first(where: { $0.windowID == windowID }) ?? content.windows.first(where: { !ownWindows.map(\.windowID).contains($0.windowID) }) else {
                throw StudioError.recorderFailed("No capturable window is available.")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = max(1, CGFloat(filter.pointPixelScale))
            pixelWidth = max(2, Int(window.frame.width * scale))
            pixelHeight = max(2, Int(window.frame.height * scale))
        case .area:
            if excludedApplications.isEmpty {
                filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            } else {
                filter = SCContentFilter(display: display, excludingApplications: excludedApplications, exceptingWindows: exceptedWindows)
            }
            let x = min(max(0, area.minX), 0.98) * CGFloat(display.width)
            let y = min(max(0, area.minY), 0.98) * CGFloat(display.height)
            let width = max(0.02, min(1, area.width)) * CGFloat(display.width)
            let height = max(0.02, min(1, area.height)) * CGFloat(display.height)
            configurationCrop = CGRect(x: x, y: y, width: width, height: height).integral
            pixelWidth = max(2, Int(configurationCrop.width))
            pixelHeight = max(2, Int(configurationCrop.height))
        }

        let scaleFactor = min(1, max(0.25, resolutionScale))
        func evenPixel(_ value: Int) -> Int { max(2, value & ~1) }
        pixelWidth = evenPixel(Int((Double(pixelWidth) * scaleFactor).rounded()))
        pixelHeight = evenPixel(Int((Double(pixelHeight) * scaleFactor).rounded()))
        let captureFPS = max(1, min(120, frameRate))
        captureDebugLog("capture: configured filter mode=\(mode.rawValue) size=\(pixelWidth)x\(pixelHeight) fps=\(captureFPS)")
        let configuration = SCStreamConfiguration()
        configuration.width = pixelWidth
        configuration.height = pixelHeight
        if mode == .area {
            configuration.sourceRect = configurationCrop
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(captureFPS.rounded()))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = showSystemCursor
        configuration.capturesAudio = recordSystemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.queueDepth = 8

        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let directory = movies.appendingPathComponent("OpenStudio Native", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Millisecond precision avoids collisions when a failed/canceled take is
        // immediately restarted within the same wall-clock second.
        let url = directory.appendingPathComponent("Capture \(Self.timestamp()).mov")
        try? FileManager.default.removeItem(at: url)
        if let capacity = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage),
           capacity < 500 * 1024 * 1024 {
            throw StudioError.recorderFailed("Not enough disk space to start recording. Keep at least 500 MB available.")
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let normalizedQuality = min(1, max(0.1, quality))
        let isHEVC = codec.lowercased() == "hevc" || codec.lowercased() == "h265"
        let bitsPerPixelFrame = (isHEVC ? 0.022 : 0.03) + (isHEVC ? 0.085 : 0.12) * normalizedQuality
        let bitrate = max(1_500_000, Int(Double(configuration.width * configuration.height) * captureFPS * bitsPerPixelFrame))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoMaxKeyFrameIntervalKey: max(1, Int(captureFPS * 2))
        ]
        // AVVideoQualityKey is intentionally omitted: software H.264 rejects
        // it with an uncatchable Objective-C exception, while hardware encoders
        // accept it. Quality is already represented by the bitrate calculation.
        if !isHEVC {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: isHEVC ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: configuration.width,
            AVVideoHeightKey: configuration.height,
            AVVideoCompressionPropertiesKey: compression
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: configuration.pixelFormat,
            kCVPixelBufferWidthKey as String: configuration.width,
            kCVPixelBufferHeightKey as String: configuration.height
        ])
        guard writer.canAdd(input) else { throw StudioError.recorderFailed("Could not configure the video writer.") }
        writer.add(input)

        if recordSystemAudio {
            let systemAudioWriterInput = makeAudioInput(sampleRate: 48_000, channels: 2, bitRate: 192_000)
            if writer.canAdd(systemAudioWriterInput) {
                writer.add(systemAudioWriterInput)
                self.systemAudioInput = systemAudioWriterInput
            }
        }

        if recordMicrophone || recordCamera {
            try startDeviceCapture(recordMicrophone: recordMicrophone, recordCamera: recordCamera, writer: writer, microphoneDeviceID: microphoneDeviceID, cameraDeviceID: cameraDeviceID)
        }

        captureDebugLog("capture: writer configured")
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        if recordSystemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)
        }

        self.writer = writer
        self.input = input
        self.pixelAdaptor = adaptor
        self.outputURL = url
        self.currentOutputURL = url
        self.stream = stream
        self.started = false
        self.sessionStartTime = nil
        captureDebugLog("capture: starting stream")
        try await stream.startCapture()
        captureDebugLog("capture: stream started")
    }

    func makeCameraPreviewLayer() -> AVCaptureVideoPreviewLayer? {
        guard let captureSession else { return nil }
        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        return layer
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            pauseWallStart = systemUptime()
        } else if let pauseWallStart {
            totalPausedDuration += max(0, systemUptime() - pauseWallStart)
            lastResumeSystemTime = systemUptime()
            self.pauseWallStart = nil
        }
    }

    func cancel() async {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        captureSession?.stopRunning()
        captureSession = nil
        writer?.cancelWriting()
        writer = nil
        input = nil
        pixelAdaptor = nil
        cameraInput = nil
        cameraPixelAdaptor = nil
        audioInput = nil
        systemAudioInput = nil
        started = false
        sessionStartTime = nil
        isPaused = false
        pauseWallStart = nil
        totalPausedDuration = 0
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        outputURL = nil
        currentOutputURL = nil
    }

    func stop() async throws -> URL {
        guard let stream, let writer, let input, let outputURL else {
            throw StudioError.recorderFailed("Recording is not active.")
        }
        try await stream.stopCapture()
        outputQueue.sync { }
        self.stream = nil
        input.markAsFinished()
        cameraInput?.markAsFinished()
        audioInput?.markAsFinished()
        systemAudioInput?.markAsFinished()
        captureSession?.stopRunning()
        captureSession = nil
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        self.writer = nil
        self.input = nil
        self.pixelAdaptor = nil
        self.cameraInput = nil
        self.cameraPixelAdaptor = nil
        self.audioInput = nil
        self.systemAudioInput = nil
        started = false
        sessionStartTime = nil
        lastMediaPresentationTimes = [:]
        if writer.status == .failed {
            let detail = writer.error.map { "\($0.localizedDescription) (\($0))" } ?? "The recording writer failed."
            throw StudioError.recorderFailed(detail)
        }
        // Keep failed/partial outputs addressable for recovery, but clear the
        // reference after a successful finalize so a later cancel cannot delete
        // a recording the user has already imported.
        self.outputURL = nil
        self.currentOutputURL = nil
        return outputURL
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard CMSampleBufferDataIsReady(sampleBuffer), let writer, let input else { return }
        if writer.status == .failed { return }
        if writer.status == .unknown {
            guard outputType == .screen else { return }
            writer.startWriting()
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            writer.startSession(atSourceTime: timestamp)
            sessionStartTime = timestamp
            captureStartUptime = timestamp.seconds
            started = true
        }

        switch outputType {
        case .screen:
            guard started,
                  input.isReadyForMoreMediaData,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let presentationTime = adjustedPresentationTime(for: sampleBuffer, input: input) else { return }
            _ = pixelAdaptor?.append(pixelBuffer, withPresentationTime: presentationTime)
        case .audio:
            appendIfStarted(sampleBuffer, to: systemAudioInput)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStopWithError?(error)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureVideoDataOutput {
            guard CMSampleBufferDataIsReady(sampleBuffer),
                  started,
                  let cameraInput,
                  cameraInput.isReadyForMoreMediaData,
                  writer?.status == .writing,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let presentationTime = adjustedPresentationTime(for: sampleBuffer, input: cameraInput) else { return }
            _ = cameraPixelAdaptor?.append(pixelBuffer, withPresentationTime: presentationTime)
        } else {
            // Push-to-talk deliberately drops microphone sample buffers while the key is up.
            // Dropping buffers preserves real-time gaps in the written audio track, so speech
            // remains synchronized when the key is pressed again.
            if pushToTalkEnabled {
                let keyCode = CGKeyCode(max(0, min(127, pushToTalkKeyCode)))
                guard CGEventSource.keyState(.combinedSessionState, key: keyCode) else { return }
            }
            appendIfStarted(sampleBuffer, to: audioInput)
        }
    }

    private func appendIfStarted(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              started,
              let input,
              input.isReadyForMoreMediaData,
              writer?.status == .writing else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let sessionStartTime, timestamp >= sessionStartTime,
           let adjusted = adjustedSampleBuffer(sampleBuffer) {
            let adjustedTimestamp = CMSampleBufferGetPresentationTimeStamp(adjusted)
            let key = ObjectIdentifier(input)
            if let last = lastMediaPresentationTimes[key], adjustedTimestamp.isValid, CMTimeCompare(adjustedTimestamp, last) <= 0 {
                return
            }
            if adjustedTimestamp.isValid {
                lastMediaPresentationTimes[key] = adjustedTimestamp
            }
            input.append(adjusted)
        }
    }

    private func adjustedPresentationTime(for sampleBuffer: CMSampleBuffer, input: AVAssetWriterInput) -> CMTime? {
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard presentationTime.isValid else { return nil }
        if isPaused { return nil }
        if let lastResumeSystemTime, presentationTime.seconds < lastResumeSystemTime {
            return nil
        }
        let pauseOffset = CMTime(seconds: totalPausedDuration, preferredTimescale: 600)
        let adjusted = CMTimeSubtract(presentationTime, pauseOffset)
        let key = ObjectIdentifier(input)
        if let last = lastMediaPresentationTimes[key], CMTimeCompare(adjusted, last) <= 0 {
            return nil
        }
        lastMediaPresentationTimes[key] = adjusted
        return adjusted
    }

    private func fallbackSampleDuration(for sampleBuffer: CMSampleBuffer) -> CMTime {
        let originalDuration = CMSampleBufferGetDuration(sampleBuffer)
        if originalDuration.isValid, originalDuration.seconds > 0 {
            return originalDuration
        }
        if let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
           CMFormatDescriptionGetMediaType(formatDescription) == kCMMediaType_Audio,
           let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) {
            let sampleRate = streamDescription.pointee.mSampleRate
            let sampleCount = max(1, CMSampleBufferGetNumSamples(sampleBuffer))
            if sampleRate > 0 {
                return CMTime(value: CMTimeValue(sampleCount), timescale: CMTimeScale(sampleRate))
            }
        }
        return CMTime(value: 1, timescale: 60)
    }

    private func adjustedSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if isPaused { return nil }
        if let lastResumeSystemTime, presentationTime.isValid, presentationTime.seconds < lastResumeSystemTime {
            return nil
        }
        let pauseOffset = CMTime(seconds: totalPausedDuration, preferredTimescale: 600)
        var entriesNeeded: CMItemCount = 0
        var queryStatus = CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &entriesNeeded)
        if queryStatus != noErr || entriesNeeded <= 0 {
            entriesNeeded = 1
        }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid), count: entriesNeeded)
        queryStatus = timings.withUnsafeMutableBufferPointer { buffer in
            CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: entriesNeeded, arrayToFill: buffer.baseAddress, entriesNeededOut: &entriesNeeded)
        }
        guard queryStatus == noErr else { return nil }
        let fallbackDuration = fallbackSampleDuration(for: sampleBuffer)
        for index in timings.indices {
            if timings[index].presentationTimeStamp.isValid {
                timings[index].presentationTimeStamp = CMTimeSubtract(timings[index].presentationTimeStamp, pauseOffset)
            } else if presentationTime.isValid {
                timings[index].presentationTimeStamp = CMTimeSubtract(presentationTime, pauseOffset)
            }
            if timings[index].decodeTimeStamp.isValid {
                timings[index].decodeTimeStamp = CMTimeSubtract(timings[index].decodeTimeStamp, pauseOffset)
            } else {
                timings[index].decodeTimeStamp = timings[index].presentationTimeStamp
            }
            if !timings[index].duration.isValid || timings[index].duration.seconds <= 0 {
                timings[index].duration = fallbackDuration
            }
        }
        var copy: CMSampleBuffer?
        let status = timings.withUnsafeMutableBufferPointer { buffer in
            CMSampleBufferCreateCopyWithNewTiming(
                allocator: nil,
                sampleBuffer: sampleBuffer,
                sampleTimingEntryCount: entriesNeeded,
                sampleTimingArray: buffer.baseAddress,
                sampleBufferOut: &copy
            )
        }
        return status == noErr ? copy : nil
    }

    private func startDeviceCapture(recordMicrophone: Bool, recordCamera: Bool, writer: AVAssetWriter, microphoneDeviceID: String?, cameraDeviceID: String?) throws {
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }

        let selectedCamera = cameraDeviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
        if recordCamera, let camera = selectedCamera {
            if let deviceInput = try? AVCaptureDeviceInput(device: camera), session.canAddInput(deviceInput) {
                session.addInput(deviceInput)
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                output.setSampleBufferDelegate(self, queue: outputQueue)
                if session.canAddOutput(output) {
                    session.addOutput(output)
                    let dimensions = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
                    let width = max(2, Int(dimensions.width))
                    let height = max(2, Int(dimensions.height))
                    let cameraWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
                        AVVideoCodecKey: AVVideoCodecType.h264,
                        AVVideoWidthKey: width,
                        AVVideoHeightKey: height,
                        AVVideoCompressionPropertiesKey: [
                            AVVideoAverageBitRateKey: max(width * height * 5, 3_000_000),
                            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                        ]
                    ])
                    cameraWriterInput.expectsMediaDataInRealTime = true
                    if writer.canAdd(cameraWriterInput) {
                        writer.add(cameraWriterInput)
                        cameraInput = cameraWriterInput
                        cameraPixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: cameraWriterInput, sourcePixelBufferAttributes: [
                            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                            kCVPixelBufferWidthKey as String: width,
                            kCVPixelBufferHeightKey as String: height
                        ])
                    }
                }
            }
        }

        let selectedMicrophone = microphoneDeviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio)
        if recordMicrophone, let microphone = selectedMicrophone {
            if let deviceInput = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(deviceInput) {
                session.addInput(deviceInput)
                let output = AVCaptureAudioDataOutput()
                output.setSampleBufferDelegate(self, queue: outputQueue)
                if session.canAddOutput(output) {
                    session.addOutput(output)
                    let microphoneInput = makeAudioInput(sampleRate: 44_100, channels: 1, bitRate: 128_000)
                    if writer.canAdd(microphoneInput) {
                        writer.add(microphoneInput)
                        audioInput = microphoneInput
                    }
                }
            }
        }

        session.commitConfiguration()
        if !session.inputs.isEmpty {
            session.startRunning()
            captureSession = session
        }
    }

    private func makeAudioInput(sampleRate: Int, channels: Int, bitRate: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate
        ])
        input.expectsMediaDataInRealTime = true
        return input
    }

    private func stopStaleWriter() {
        input?.markAsFinished()
        cameraInput?.markAsFinished()
        audioInput?.markAsFinished()
        systemAudioInput?.markAsFinished()
        captureSession?.stopRunning()
        captureSession = nil
        if let writer, writer.status == .writing { writer.cancelWriting() }
        writer = nil
        input = nil
        pixelAdaptor = nil
        cameraInput = nil
        cameraPixelAdaptor = nil
        audioInput = nil
        systemAudioInput = nil
        stream = nil
        started = false
        sessionStartTime = nil
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        return formatter.string(from: Date())
    }
}
