import SwiftUI
import AVFoundation
import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

private struct SendableNSImageBox: @unchecked Sendable {
    let image: NSImage?
}

private func renderCompositionFreezeFrame(asset: AVAsset?, videoComposition: AVVideoComposition?, time: CMTime) async -> NSImage? {
    guard let asset, time.seconds.isFinite else { return nil }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.videoComposition = videoComposition
    generator.maximumSize = CGSize(width: 1440, height: 1440)
    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.06, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.06, preferredTimescale: 600)
    return await withCheckedContinuation { continuation in
        generator.generateCGImageAsynchronously(for: time) { image, _, _ in
            if let image {
                continuation.resume(returning: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
            } else {
                continuation.resume(returning: nil)
            }
        }
    }
}


private func loadMediaDurations(paths: [String]) async -> [String: Double] {
    var loaded: [String: Double] = [:]
    for path in paths {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
            loaded[path] = seconds
        }
    }
    return loaded
}

@MainActor
final class StudioState: ObservableObject {
    nonisolated(unsafe) static var previewFocusToggleCount = 0
    nonisolated(unsafe) static var playbackToggleCount = 0
    let player = AVPlayer()

    @Published var mediaURL: URL?
    @Published var sourceDuration: Double = 0
    @Published var duration: Double = 0
    @Published var compositionOutputSize: CGSize = .zero
    @Published var compositionNaturalVideoSize: CGSize = .zero
    @Published var currentTime: Double = 0
    @Published var clips: [TimelineClip] = []
    @Published var zooms: [ZoomSegment] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var cameraLayouts: [CameraLayout] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var masks: [MaskSegment] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var captions: [CaptionSegment] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var titleCards: [TitleCardSegment] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var annotations: [AnnotationSegment] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var shortcuts: [ShortcutOverlay] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var cursorSegments: [CursorSegment] = [] { didSet { visualOverlayContentDidChange() } }
    @Published var audioSegments: [AudioSegment] = [] {
        didSet {
            guard !suppressesDirtyTracking else { return }
            hasUnsavedChanges = true
            // Volume/keyframe edits are audible composition changes, not merely
            // metadata. Debounced invalidation keeps the preview and a later
            // export on the same gain curve even while a slider is being dragged.
            if !clips.isEmpty {
                scheduleCompositionRefresh()
            }
        }
    }
    @Published var transcript: [TranscriptWord] = []
    @Published var interactionEvents: [InteractionEvent] = []
    @Published var settings = ProjectSettings() {
        didSet {
            if !suppressesDirtyTracking {
                hasUnsavedChanges = true
            }
            // Visual settings are edited through many independent SwiftUI controls.
            // Debounce once centrally so picker/color/toggle edits invalidate the
            // rendered preview just like slider edits; otherwise an already-open
            // composition can keep stale cursor/click/canvas settings until reload.
            if !clips.isEmpty {
                scheduleCompositionRefresh()
            }
        }
    }
    @Published var hasUnsavedChanges = false
    @Published var previewFocusMode = false
    @Published var selectedClipID: UUID?
    @Published var exportFormat: StudioExportFormat = .mp4
    @Published var projectURL: URL?
    @Published var isRecording = false
    @Published var isRecordingPaused = false
    @Published var recordingStartedAt: Date?
    @Published var recordingCountdownRemaining = 0
    @Published var recordingDrawingTool: RecordingDrawingTool = .none
    @Published var isPreparingRecording = false
    @Published var isPlaying = false
    @Published var isExporting = false
    @Published var isTranscribing = false
    @Published var isRecordingVoiceover = false
    @Published var isScanningSensitive = false
    @Published var sensitiveCustomPhrases = ""
    @Published var screenTextMatches: [ScreenTextMatch] = []
    @Published var screenSearchQuery = ""
    @Published var isSearchingScreenText = false
    @Published var availableWindows: [CapturableWindowInfo] = []
    @Published var availableMicrophones: [CapturableDeviceInfo] = []
    @Published var availableCameras: [CapturableDeviceInfo] = []
    @Published var availableDisplays: [CapturableDisplayInfo] = []
    @Published var waveformSamples: [Float] = []
    @Published var snappingGuideTime: Double?
    /// Short-lived still of the target frame in a newly built composition.
    /// AVPlayer needs a decode ramp after its item is replaced; covering only
    /// that ramp prevents structural edits from flashing black without hiding
    /// genuine post-edit content.
    @Published var compositionFreezeFrame: NSImage?
    /// Transient direct-manipulation feedback for clip drag reordering. This
    /// is not project data and is never checkpointed or persisted.
    @Published var clipReorderIndicatorTime: Double?
    /// View-only timeline magnification. It is intentionally editor chrome
    /// rather than project data: changing it must never dirty or checkpoint a
    /// project, but it persists for the lifetime of the editing session.
    @Published var timelineMagnification: Double = 1
    /// Transient inspector navigation request. Overlays remain model objects
    /// rather than a second selection system; tapping a lane pill asks the
    /// inspector to scroll directly to the matching editing section.
    @Published var inspectorScrollAnchor: String?
    @Published var inspectorScrollRequestID = UUID()
    @Published var canUndo = false
    @Published var canRedo = false
    private var overlapGestureBaselines: [UUID: [TimelineClip]] = [:]
    private var clipTimingGestureBaselines: [UUID: [TimelineClip]] = [:]
    private var transitionDurationGestureBaseline: [TimelineClip]?
    @Published var recoverableRecordingURL: URL?
    /// Non-fatal capture input problems (missing device, denied permission)
    /// surfaced inside the floating recording HUD, because the editor window
    /// — and therefore its status line — is usually hidden while recording.
    @Published var recordingInputWarnings: [String] = []
    @Published var lastExportedURL: URL?
    @Published var localShareLink: String?
    @Published var shareServerURL: String = UserDefaults.standard.string(forKey: "shareServerURL") ?? ""
    @Published var shareServerTokenConfigured = KeychainStore.secret(account: "shareServerToken")?.isEmpty == false
    @Published var shareDestinations: [ShareDestination] = []
    @Published var sharePluginURLs: [URL] = []
    @Published var showQuickExport = false
    @Published var recentProjectPaths: [String] = []
    @Published var customPresetNames: [String] = []
    @Published var exportProgress: Double = 0
    private var exportTask: Task<Void, Never>?
    @Published var statusMessage = "Import a recording or capture your screen."
    @Published var lastError: String?

    private let recorder = ScreenRecorder()
    private let interactionRecorder = InteractionRecorder()
    private var cancelRecordingPreparation = false
    private var isStoppingRecording = false
    private var recordingSessionToken = 0
    private let voiceoverRecorder = VoiceoverRecorder()
    private var timeObserver: Any?
    private var compositionGeneration = 0
    private var compositionTask: Task<Void, Never>?
    private var compositionRefreshInFlight = false
    private var lastCompositionCacheKey: CompositionCacheKey?
    private var scheduledCompositionRefresh: Task<Void, Never>?
    private var waveformMediaPath: String?
    private var mediaSourceDurations: [String: Double] = [:]
    private var suppressesDirtyTracking = false
    private var undoStack: [ProjectDocument] = []
    private var redoStack: [ProjectDocument] = []
    private var localHotkeyMonitor: Any?
    private var globalHotkeyMonitor: Any?
    private var uiProbeReportTimer: Timer?
    private var uiProbeMouseMonitor: Any?
    private var uiProbeLastMouseHitTest = ""
    private var uiProbeMouseUpCount = 0
    private var uiProbeLastMouseUpHitTest = ""
    private var uiProbeLastKeyEvent = ""

    init() {
        recentProjectPaths = UserDefaults.standard.stringArray(forKey: "recentProjectPaths") ?? []
        customPresetNames = ((try? PresetStore.load()) ?? [:]).keys.sorted()
        refreshShareDestinations()
        detectRecoverableRecording()
        cleanStaleTemporaryMedia()
        // Ten updates per second are enough for the mm:ss readout and slider while
        // leaving main-thread/event-processing headroom on older Intel Macs.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.currentTime = time.seconds.isFinite ? time.seconds : 0
            }
        }
        // AVPlayer does not rate-reset at end of playback, so without this the
        // transport button keeps showing the playing state and the next toggle
        // goes the wrong direction.
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.isPlaying = false
            }
        }
        localHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let semanticModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let probeCharacters = event.charactersIgnoringModifiers ?? ""
            let probeScalars = probeCharacters.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: ",")
            self.uiProbeLastKeyEvent = "keyCode=\(event.keyCode) modifiers=\(semanticModifiers.rawValue) chars=\(probeCharacters) scalars=\(probeScalars)"
            guard self.handleRecordingHotkey(event) || self.handleEditingHotkey(event) else { return event }
            return nil
        }
        globalHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return }
            Task { @MainActor in _ = self.handleRecordingHotkey(event) }
        }
        refreshRecordingInputs()
    }

    private func cleanStaleTemporaryMedia() {
        // Crash/interrupted exports can leave large generated click tracks and
        // ProRes delivery masters in NSTemporaryDirectory. They are safe to
        // reclaim once old: a running editor may still reference a fresh file,
        // while no composition from a previous launch can survive process exit.
        let temporary = FileManager.default.temporaryDirectory
        let prefixes = ["openstudio-clicks-", "openstudio-delivery-", "openstudio-delivery-master-", "openstudio-batch-", "openstudio-x264-"]
        let cutoff = Date().addingTimeInterval(-6 * 60 * 60)
        guard let children = try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return }
        for child in children where prefixes.contains(where: { child.lastPathComponent.hasPrefix($0) }) {
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? FileManager.default.removeItem(at: child)
            }
        }
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let localHotkeyMonitor {
            NSEvent.removeMonitor(localHotkeyMonitor)
        }
        if let globalHotkeyMonitor {
            NSEvent.removeMonitor(globalHotkeyMonitor)
        }
        if let uiProbeMouseMonitor {
            NSEvent.removeMonitor(uiProbeMouseMonitor)
        }
    }


    /// Records the exact AppKit hit-test owner for probe-generated mouse-downs.
    /// This distinguishes a real SwiftUI control defect from an embedded media
    /// view swallowing events on macOS runners where no human can inspect the UI.
    private static func describeMouseHitTest(_ event: NSEvent) -> String {
        guard let window = event.window, let contentView = window.contentView else { return "no-window" }
        let hitPoint = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = contentView.hitTest(hitPoint) else { return "no-hit" }
        var parts: [String] = []
        var current: NSView? = hit
        while let view = current {
            parts.append(String(describing: type(of: view)))
            current = view.superview
        }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        return "screen=\(Int(screenPoint.x)),\(Int(screenPoint.y)) hit=" + parts.joined(separator: " <- ")
    }

    /// Writes a compact machine-readable snapshot for the native UI probe.
    /// The probe is intentionally opt-in through a launch argument so normal
    /// editor use has no test harness overhead or file writes.
    func installUIProbeReporting(path: String) {
        uiProbeReportTimer?.invalidate()
        if uiProbeMouseMonitor == nil {
            uiProbeMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] event in
                // Local event monitors are delivered on the application's main
                // thread. Updating the diagnostic synchronously preserves the
                // exact hit-test owner for the click currently being measured.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if event.type == .leftMouseUp || event.type == .rightMouseUp {
                        self.uiProbeMouseUpCount += 1
                        self.uiProbeLastMouseUpHitTest = Self.describeMouseHitTest(event)
                    } else {
                        self.uiProbeLastMouseHitTest = Self.describeMouseHitTest(event)
                    }
                }
                return event
            }
        }
        writeUIProbeReport(path: path)
        uiProbeReportTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.writeUIProbeReport(path: path)
            }
        }
    }

    private func writeUIProbeReport(path: String) {
        processUIProbeScreenshotRequest(reportPath: path)
        var payload: [String: Any] = [
            "canEdit": canEdit,
            "isPlaying": isPlaying,
            "playerRate": Double(player.rate),
            "playerItemStatus": player.currentItem?.status.rawValue ?? -1,
            "applicationActive": NSApplication.shared.isActive,
            "applicationClass": String(describing: type(of: NSApplication.shared)),
            "isExporting": isExporting,
            "exportFormat": exportFormat.rawValue,
            "isRecording": isRecording,
            "isRecordingPaused": isRecordingPaused,
            "isPreparingRecording": isPreparingRecording,
            "recordingCountdownRemaining": recordingCountdownRemaining,
            "recordingMarkerCount": interactionEvents.filter { $0.type == .marker }.count,
            "recordingDrawingTool": recordingDrawingTool.rawValue,
            "isTranscribing": isTranscribing,
            "previewFocusMode": previewFocusMode,
            "previewFocusToggleCount": Self.previewFocusToggleCount,
            "previewFocusMenuDebug": menuItemDebug(menuTitle: "Preview", itemTitle: "Preview Focus"),
            "timelineZoomMenuDebug": menuItemDebug(menuTitle: "Timeline", itemTitle: "Zoom Timeline In"),
            "playbackToggleCount": Self.playbackToggleCount,
            "currentTime": currentTime,
            "duration": duration,
            "timelineDocumentDuration": TimelineMapper.duration(for: clips),
            "timelineMagnification": timelineMagnification,
            "clipCount": clips.count,
            "clipOrder": clips.map { $0.id.uuidString },
            "clipSourceStarts": clips.map { $0.sourceStart },
            "clipSourceEnds": clips.map { $0.sourceEnd },
            "firstZoomStart": zooms.first?.start ?? -1,
            "firstZoomEnd": zooms.first?.end ?? -1,
            "selectedClip": selectedClipID?.uuidString ?? "",
            "zoomCount": zooms.count,
            "cameraLayoutCount": cameraLayouts.count,
            "maskCount": masks.count,
            "captionCount": captions.count,
            "cursorSegmentCount": cursorSegments.count,
            "shortcutCount": shortcuts.count,
            "titleCardCount": titleCards.count,
            "annotationCount": annotations.count,
            "canUndo": canUndo,
            "canRedo": canRedo,
            "hasUnsavedChanges": hasUnsavedChanges,
            "statusMessage": statusMessage,
            "lastExportedPath": lastExportedURL?.path ?? "",
            "lastError": lastError ?? "",
            "projectPath": projectURL?.path ?? "",
            "mediaPath": mediaURL?.path ?? "",
            "recordingMode": settings.recordingMode.rawValue,
            "speakerNotes": settings.speakerNotes,
            "speakerNotesShown": settings.speakerNotesShown,
            "availableDisplayCount": availableDisplays.count,
            "availableWindowCount": availableWindows.count,
            "canvasPadding": settings.padding,
            "canvasCornerRadius": settings.cornerRadius,
            "canvasShadow": settings.shadow,
            "backgroundHex": settings.backgroundHex,
            "lastMouseHitTest": uiProbeLastMouseHitTest,
            "mouseUpCount": uiProbeMouseUpCount,
            "lastMouseUpHitTest": uiProbeLastMouseUpHitTest,
            "lastKeyEvent": uiProbeLastKeyEvent,
            "clipBodyDragCount": UIProbeTimelineDiagnostics.clipBodyDragCount,
            "clipTrimDragCount": UIProbeTimelineDiagnostics.clipTrimDragCount,
            "overlayMoveDragCount": UIProbeTimelineDiagnostics.overlayMoveDragCount,
            "overlayEdgeDragCount": UIProbeTimelineDiagnostics.overlayEdgeDragCount,
            "overlayMoveTranslations": UIProbeTimelineDiagnostics.overlayMoveTranslations,
            "overlayMoveLocationDeltas": UIProbeTimelineDiagnostics.overlayMoveLocationDeltas,
            "overlayMoveFinalTranslationX": UIProbeTimelineDiagnostics.overlayMoveFinalTranslationX,
            "overlayMoveFinalLocationDeltaX": UIProbeTimelineDiagnostics.overlayMoveFinalLocationDeltaX,
            "overlayMoveLastStartLocationX": UIProbeTimelineDiagnostics.overlayMoveLastStartLocationX,
            "overlayMoveLastWidth": UIProbeTimelineDiagnostics.overlayMoveLastWidth,
            "overlayMoveLastTrackWidth": UIProbeTimelineDiagnostics.overlayMoveLastTrackWidth,
            "clipBodyLastTranslationX": UIProbeTimelineDiagnostics.clipBodyLastTranslationX,
            "clipBodyLastLocationDeltaX": UIProbeTimelineDiagnostics.clipBodyLastLocationDeltaX,
            "clipBodyLastWidth": UIProbeTimelineDiagnostics.clipBodyLastWidth,
            "clipBodyLastProposedCenter": UIProbeTimelineDiagnostics.clipBodyLastProposedCenter,
            "clipBodyLastInsertion": UIProbeTimelineDiagnostics.clipBodyLastInsertion
        ]
        if let window = NSApplication.shared.windows.first(where: { $0.isVisible }) {
            payload["windowKey"] = window.isKeyWindow
            if let responder = window.firstResponder {
                payload["firstResponderType"] = String(describing: type(of: responder))
            } else {
                payload["firstResponderType"] = "none"
            }
            payload["windowWidth"] = Double(window.frame.width)
            payload["windowHeight"] = Double(window.frame.height)
            payload["contentWidth"] = Double(window.contentView?.frame.width ?? 0)
            payload["contentHeight"] = Double(window.contentView?.frame.height ?? 0)
            let layout = window.contentLayoutRect
            payload["layoutX"] = Double(layout.minX)
            payload["layoutY"] = Double(layout.minY)
            payload["layoutWidth"] = Double(layout.width)
            payload["layoutHeight"] = Double(layout.height)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])
    }

    /// The CI probe cannot rely on Screen Recording permission being granted to
    /// an ephemeral runner process. A tiny file-based request therefore lets the
    /// application capture its own window as a fallback while keeping all such
    /// instrumentation strictly opt-in.
    private func processUIProbeScreenshotRequest(reportPath: String) {
        let directory = (reportPath as NSString).deletingLastPathComponent
        let requestPath = (directory as NSString).appendingPathComponent("screenshot-request.txt")
        guard let rawName = try? String(contentsOfFile: requestPath, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: requestPath)
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = trimmed.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
        guard !allowed.isEmpty else { return }
        let outputPath = (directory as NSString).appendingPathComponent(allowed)
        captureUIProbeWindow(to: outputPath)
    }

    private func captureUIProbeWindow(to outputPath: String) {
        guard let window = NSApplication.shared.windows.first(where: { $0.isVisible }),
              let view = window.contentView else { return }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try? FileManager.default.createDirectory(atPath: (outputPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: outputPath), options: [.atomic])
    }

    private func handleEditingHotkey(_ event: NSEvent) -> Bool {
        guard canEdit, !isRecording, !isPreparingRecording else { return false }
        if event.window?.firstResponder is NSTextView || event.window?.firstResponder is NSTextField {
            return false
        }
        // Arrow keys can also carry numericPad/function bits on real keyboards;
        // compare only the semantic modifiers users intentionally hold. Commands
        // already bound in the menu are deliberately excluded here: AppKit would
        // otherwise be able to perform the menu action and this fallback for one
        // key press, producing duplicate playback/edit operations.
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.keyCode == 49, modifiers.isEmpty {
            togglePlayback()
            return true
        }
        // Keep the menu item visible for discovery, but handle the shortcut in
        // the editor monitor. Shift-Command-F is consumed by macOS before the
        // application on some systems; Command-Option-F remains mnemonic and is
        // delivered reliably while avoiding a menu key-equivalent dispatch path.
        if event.keyCode == 3, modifiers == [.command, .option] {
            togglePreviewFocusMode()
            return true
        }
        if event.keyCode == 51, modifiers.isEmpty, let selectedClipID {
            deleteClip(selectedClipID)
            return true
        }
        // The menu owns the canonical Shift-Command-+ zoom-in shortcut. Accept
        // the common unshifted Command-= spelling here as an alternate key, not
        // as a duplicate of the menu-bound shifted gesture.
        if event.keyCode == 24, modifiers == [.command] {
            adjustTimelineMagnification(multiplying: 1.35)
            return true
        }
        if event.keyCode == 123, modifiers.isEmpty || modifiers == [.shift] {
            seek(max(0, currentTime - (modifiers.contains(.shift) ? 1 : 1.0 / 30.0)))
            return true
        }
        if event.keyCode == 124, modifiers.isEmpty || modifiers == [.shift] {
            seek(min(duration, currentTime + (modifiers.contains(.shift) ? 1 : 1.0 / 30.0)))
            return true
        }
        return false
    }

    private func handleRecordingHotkey(_ event: NSEvent) -> Bool {
        guard isRecording else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.keyCode == 49, modifiers == [.option] {
            toggleRecordingPause()
            return true
        }
        if event.keyCode == 46, modifiers == [.command, .shift] {
            addRecordingMarker()
            return true
        }
        if event.keyCode == 47, modifiers == [.command, .shift] {
            toggleRecording()
            return true
        }
        return false
    }

    var canEdit: Bool { !clips.isEmpty && duration > 0 }

    var previewExportOutputSize: CGSize {
        guard compositionNaturalVideoSize.width > 0, compositionNaturalVideoSize.height > 0 else {
            return compositionOutputSize
        }
        return CompositionEngine.makeOutputSize(naturalVideoSize: compositionNaturalVideoSize, settings: settings)
    }
    var selectedDuration: Double { duration }
    var trimStart: Double {
        clips.first?.sourceStart ?? 0
    }
    var trimEnd: Double {
        clips.first?.sourceEnd ?? duration
    }

    private struct CompositionCacheKey: Hashable {
        var document: ProjectDocument
        var mediaRevision: String
    }

    func currentDocument() -> ProjectDocument {
        ProjectDocument(
            version: 2,
            mediaPath: mediaURL?.path,
            trimStart: clips.first?.sourceStart,
            trimEnd: clips.first?.sourceEnd,
            clips: clips,
            zooms: zooms,
            cameraLayouts: cameraLayouts,
            masks: masks,
            captions: captions,
            titleCards: titleCards,
            annotations: annotations,
            shortcuts: shortcuts,
            cursorSegments: cursorSegments,
            audioSegments: audioSegments,
            transcript: transcript,
            interactionEvents: interactionEvents,
            settings: settings
        )
    }

    func importMedia() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .quickTimeMovie, .mpeg4Movie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        guard confirmDiscardingUnsavedChanges() else { return }
        let urls = panel.urls
        if urls.count <= 1, let url = urls.first {
            loadMedia(url)
        } else if !urls.isEmpty {
            loadMediaSequence(urls)
        }
    }

    func appendMedia() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .quickTimeMovie, .mpeg4Movie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        appendMediaFiles(panel.urls)
    }

    private func appendMediaFiles(_ urls: [URL]) {
        checkpoint()
        statusMessage = "Adding \(urls.count) clip\(urls.count == 1 ? "" : "s")…"
        Task {
            var additions: [TimelineClip] = []
            var loadedDurations: [String: Double] = [:]
            for url in urls {
                let asset = AVURLAsset(url: url)
                let seconds = (try? await asset.load(.duration).seconds) ?? 0
                guard seconds.isFinite, seconds > 0 else { continue }
                additions.append(TimelineClip(mediaPath: url.path, sourceStart: 0, sourceEnd: seconds))
                loadedDurations[url.path] = seconds
            }
            await MainActor.run {
                for (path, seconds) in loadedDurations {
                    mediaSourceDurations[path] = seconds
                }
                clips.append(contentsOf: additions)
                selectedClipID = additions.first?.id ?? selectedClipID
                sourceDuration = max(sourceDuration, additions.map(\.sourceEnd).max() ?? 0)
                statusMessage = additions.isEmpty ? "No readable video clips selected." : "Added \(additions.count) clip\(additions.count == 1 ? "" : "s")."
                refreshComposition(preserveTime: true)
            }
        }
    }

    private func loadMediaSequence(_ urls: [URL]) {
        statusMessage = "Loading \(urls.count) clips…"
        Task {
            var newClips: [TimelineClip] = []
            var loadedDurations: [String: Double] = [:]
            for url in urls {
                let asset = AVURLAsset(url: url)
                let seconds = (try? await asset.load(.duration).seconds) ?? 0
                guard seconds.isFinite, seconds > 0 else { continue }
                newClips.append(TimelineClip(mediaPath: url.path, sourceStart: 0, sourceEnd: seconds))
                loadedDurations[url.path] = seconds
            }
            await MainActor.run {
                for (path, seconds) in loadedDurations {
                    mediaSourceDurations[path] = seconds
                }
                guard let first = urls.first, !newClips.isEmpty else {
                    lastError = "No readable video clips selected."
                    return
                }
                mediaURL = first
                projectURL = nil
                sourceDuration = newClips.map(\.sourceEnd).max() ?? 0
                clips = newClips
                selectedClipID = newClips.first?.id
                zooms = []
                cameraLayouts = []
                masks = []
                captions = []
                annotations = []
                shortcuts = []
                cursorSegments = []
                audioSegments = []
                transcript = []
                interactionEvents = []
                statusMessage = "\(newClips.count) clips"
                hasUnsavedChanges = true
                refreshComposition(preserveTime: false)
            }
        }
    }

    func loadMedia(_ url: URL, recordedInteractionEvents: [InteractionEvent] = []) {
        mediaURL = url
        projectURL = nil
        statusMessage = "Loading \(url.lastPathComponent)…"
        Task {
            do {
                let asset = AVURLAsset(url: url)
                let assetDuration = try await asset.load(.duration).seconds
                let seconds = assetDuration.isFinite ? assetDuration : 0
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                await MainActor.run {
                    sourceDuration = seconds
                    let clip = TimelineClip(mediaPath: url.path, sourceStart: 0, sourceEnd: max(0.05, seconds))
                    mediaSourceDurations[url.path] = seconds
                    clips = [clip]
                    selectedClipID = clip.id
                    zooms = []
                    cameraLayouts = []
                    masks = []
                    captions = []
                    annotations = []
                    shortcuts = []
                    cursorSegments = []
                    audioSegments = []
                    transcript = []
                    interactionEvents = recordedInteractionEvents
                    if !recordedInteractionEvents.isEmpty {
                        cursorSegments = [CursorSegment(start: 0, end: max(0.05, seconds))]
                        let capturedEdits = CaptureDrawingConverter.edits(from: recordedInteractionEvents, duration: max(0.05, seconds))
                        annotations = capturedEdits.annotations
                        masks = capturedEdits.masks
                        shortcuts = recordedInteractionEvents.compactMap { event in
                            guard event.type == .keyDown, let keys = event.keys, !keys.isEmpty else { return nil }
                            return ShortcutOverlay(start: max(0, event.time - 0.08), end: min(seconds, event.time + 1.15), keys: keys)
                        }
                    }
                    if videoTracks.count > 1 {
                        settings.cameraEnabled = true
                        cameraLayouts = [CameraLayout(start: 0, end: max(0.05, seconds))]
                    }
                    if seconds > 2 {
                        zooms = [ZoomSegment(start: min(1, seconds * 0.15), end: min(seconds * 0.55, 5), scale: 1.7)]
                    }
                    statusMessage = url.lastPathComponent
                    hasUnsavedChanges = true
                    refreshComposition(preserveTime: false)
                }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    func apply(document: ProjectDocument, projectURL: URL?, preserveTime: Bool = false) {
        suppressesDirtyTracking = true
        mediaURL = document.clips.first.flatMap { URL(fileURLWithPath: $0.mediaPath) } ?? document.mediaPath.map { URL(fileURLWithPath: $0) }
        clips = document.clips
        zooms = document.zooms
        cameraLayouts = document.cameraLayouts
        masks = document.masks
        captions = document.captions
        titleCards = document.titleCards
        annotations = document.annotations
        shortcuts = document.shortcuts
        cursorSegments = document.cursorSegments
        audioSegments = document.audioSegments
        transcript = document.transcript
        interactionEvents = document.interactionEvents
        settings = document.settings
        suppressesDirtyTracking = false
        selectedClipID = clips.first?.id
        self.projectURL = projectURL
        sourceDuration = clips.map(\.sourceEnd).max() ?? 0
        preloadMediaDurations(for: clips.map(\.mediaPath))
        statusMessage = projectURL?.lastPathComponent ?? mediaURL?.lastPathComponent ?? "Project opened"
        refreshComposition(preserveTime: preserveTime)
    }

    func togglePreviewFocusMode() {
        Self.previewFocusToggleCount += 1
        previewFocusMode.toggle()
    }

    private func menuItemDebug(menuTitle: String, itemTitle: String) -> [String: Any] {
        guard let menu = NSApplication.shared.mainMenu?.items.first(where: { $0.title == menuTitle })?.submenu,
              let item = menu.items.first(where: { $0.title == itemTitle }) else {
            return ["installed": false]
        }
        return [
            "installed": true,
            "enabled": item.isEnabled,
            "hidden": item.isHidden,
            "keyEquivalent": item.keyEquivalent,
            "keyEquivalentModifierMask": item.keyEquivalentModifierMask.rawValue,
            "targetClass": item.target.map { String(describing: type(of: $0)) } ?? "nil",
            "action": item.action.map(NSStringFromSelector) ?? "nil",
            "representedObject": item.representedObject.map { String(describing: type(of: $0)) } ?? "nil",
        ]
    }

    func canvasSliderBinding(_ keyPath: WritableKeyPath<ProjectSettings, Double>) -> Binding<Double> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { newValue in
                self.settings[keyPath: keyPath] = newValue
                self.scheduleCompositionRefresh()
            }
        )
    }


    /// Applies the project-wide transition picker to structural clip overlaps.
    /// Crossfade is fundamentally different from dip/flash/blur: it changes
    /// timeline arithmetic because adjacent clips genuinely coexist in time.
    /// The other legacy effects remain non-destructive boundary treatments and
    /// therefore explicitly clear overlap data when selected.
    func setClipTransitionStyle(_ style: String) {
        guard settings.clipTransitionStyle != style else { return }
        checkpoint()
        let oldClips = clips
        settings.clipTransitionStyle = style
        if style.lowercased() == "crossfade" || style.lowercased() == "overlap" {
            synchronizeCrossfadeOverlaps()
            remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
            statusMessage = "Crossfade overlap applied to clip boundaries"
        } else {
            for index in clips.indices {
                clips[index].overlapAfter = 0
                clips[index].transitionAfter = nil
                clips[index].transitionDurationAfter = nil
            }
            remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
            statusMessage = "Clip transition style updated"
        }
        refreshComposition()
    }

    func setClipTransitionDuration(_ value: Double) {
        let oldClips = clips
        settings.clipTransitionDuration = value
        if settings.clipTransitionStyle.lowercased() == "crossfade" || settings.clipTransitionStyle.lowercased() == "overlap" {
            if synchronizeCrossfadeOverlaps(), transitionDurationGestureBaseline == nil {
                remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
            }
        }
    }

    /// Project-wide transition-duration drags use the same structural editing
    /// contract as per-boundary overlap drags: one undo checkpoint at gesture
    /// start, live timeline feedback while dragging, then one deterministic
    /// overlay remap from the original baseline when the gesture finishes.
    func beginClipTransitionDurationGesture() {
        checkpoint()
        transitionDurationGestureBaseline = clips
    }

    func endClipTransitionDurationGesture() {
        guard let baseline = transitionDurationGestureBaseline else { return }
        transitionDurationGestureBaseline = nil
        remapPlaybackTimedElementsForClipTimingChange(from: baseline)
        refreshComposition(preserveTime: true)
    }

    func boundaryTransitionStyle(at index: Int) -> String {
        TimelineMapper.transitionStyle(after: index, in: clips, settings: settings)
    }

    func boundaryTransitionDuration(at index: Int) -> Double {
        TimelineMapper.transitionDuration(after: index, in: clips, settings: settings)
    }

    /// Applies a concrete transition override to one edge. Unlike the Canvas
    /// project-wide picker (an intentional batch operation), this leaves every
    /// other boundary untouched. Choosing crossfade materializes structural
    /// overlap immediately; choosing any legacy style removes that overlap.
    func setClipBoundaryTransitionStyle(clipID: UUID, style: String) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }), index + 1 < clips.count else { return }
        let normalized = style.lowercased()
        checkpoint()
        let oldClips = clips
        let duration = max(0.12, min(1.5, clips[index].transitionDurationAfter ?? (clips[index].overlapAfter > 0.001 ? clips[index].overlapAfter : settings.clipTransitionDuration)))
        clips[index].transitionAfter = normalized
        clips[index].transitionDurationAfter = duration
        if normalized == "crossfade" || normalized == "overlap" {
            clips[index].overlapAfter = duration
        } else {
            clips[index].overlapAfter = 0
        }
        remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
        statusMessage = "Boundary transition updated"
        refreshComposition()
    }

    func setClipBoundaryTransitionDuration(clipID: UUID, value: Double) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }), index + 1 < clips.count else { return }
        let duration = max(0.12, min(1.5, value))
        clips[index].transitionDurationAfter = duration
        if boundaryTransitionStyle(at: index) == "crossfade" || boundaryTransitionStyle(at: index) == "overlap" {
            clips[index].overlapAfter = duration
        }
        refreshComposition()
    }

    func resetClipBoundaryTransition(clipID: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }), index + 1 < clips.count else { return }
        guard clips[index].transitionAfter != nil || clips[index].transitionDurationAfter != nil else { return }
        checkpoint()
        let oldClips = clips
        clips[index].transitionAfter = nil
        clips[index].transitionDurationAfter = nil
        if settings.clipTransitionStyle.lowercased() == "crossfade" || settings.clipTransitionStyle.lowercased() == "overlap" {
            clips[index].overlapAfter = max(0.12, min(1.5, settings.clipTransitionDuration))
        } else {
            clips[index].overlapAfter = 0
        }
        remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
        statusMessage = "Boundary transition reset to project default"
        refreshComposition()
    }

    private func remapPlaybackTimedElementsForClipTimingChange(from oldClips: [TimelineClip]) {
        guard oldClips != clips else { return }
        var document = currentDocument()
        document.remapPlaybackTimedElements(from: oldClips)
        zooms = document.zooms
        cameraLayouts = document.cameraLayouts
        masks = document.masks
        captions = document.captions
        titleCards = document.titleCards
        annotations = document.annotations
        shortcuts = document.shortcuts
        cursorSegments = document.cursorSegments
        audioSegments = document.audioSegments
    }

    @discardableResult
    private func synchronizeCrossfadeOverlaps() -> Bool {
        guard clips.count > 1 else {
            if clips.indices.contains(0), clips[0].overlapAfter != 0 || clips[0].transitionAfter != nil || clips[0].transitionDurationAfter != nil {
                clips[0].overlapAfter = 0
                clips[0].transitionAfter = nil
                clips[0].transitionDurationAfter = nil
                return true
            }
            return false
        }
        let duration = max(0.12, min(1.5, settings.clipTransitionDuration))
        var changed = false
        for index in clips.indices {
            let target = index + 1 < clips.count ? duration : 0
            if abs(clips[index].overlapAfter - target) > 0.001 {
                clips[index].overlapAfter = target
                changed = true
            }
            // A project-wide transition edit is deliberately a batch normalize:
            // per-edge customizations are reset so the picker means what it says.
            if clips[index].transitionAfter != nil || clips[index].transitionDurationAfter != nil {
                clips[index].transitionAfter = nil
                clips[index].transitionDurationAfter = nil
                changed = true
            }
        }
        return changed
    }

    private func visualOverlayContentDidChange() {
        guard !suppressesDirtyTracking else { return }
        hasUnsavedChanges = true
        // Overlay timing is visible composition data. Debouncing rather than
        // synchronous rebuilding keeps direct-manipulation gestures fluid while
        // still making inspector edits live without a separate Apply click.
        if !clips.isEmpty {
            scheduleCompositionRefresh()
        }
    }

    private func scheduleCompositionRefresh() {
        scheduledCompositionRefresh?.cancel()
        scheduledCompositionRefresh = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            refreshComposition()
        }
    }

    func refreshComposition(preserveTime: Bool = true) {
        guard !clips.isEmpty else {
            compositionTask?.cancel()
            compositionRefreshInFlight = false
            lastCompositionCacheKey = nil
            player.replaceCurrentItem(with: nil)
            duration = 0
            return
        }
        // Replacing the player item always stops the transport. Async analysis
        // (automatic zooms, waveform, telemetry) can finish while the user is
        // simply watching playback, so without remembering the transport state
        // a background refresh silently freezes playback mid-watch while the UI
        // still shows the playing state.
        let wasPlaying = isPlaying
        analyzeWaveformIfNeeded()
        let rememberedTime = preserveTime ? currentTime : 0
        let document = currentDocument()
        let cacheKey = CompositionCacheKey(document: compositionCacheDocument(for: document), mediaRevision: compositionMediaRevision(for: document))
        // Rebuilding an AV composition is by far the most expensive editor
        // operation. Inspector Apply buttons and asynchronous analysis callbacks
        // can ask for a refresh without any effective project/media change; in
        // that case the existing player item is already the correct render model.
        if player.currentItem != nil, cacheKey == lastCompositionCacheKey {
            // A revert can race with a build for the now-unwanted revision. Cancel
            // that stale build; the player already contains the requested document.
            if compositionRefreshInFlight {
                compositionGeneration += 1
                compositionTask?.cancel()
                compositionRefreshInFlight = false
            }
            return
        }
        compositionGeneration += 1
        let generation = compositionGeneration
        compositionTask?.cancel()
        compositionRefreshInFlight = true
        compositionTask = Task {
            do {
                try Task.checkCancellation()
                let composition = try await CompositionEngine.compose(document: document)
                try Task.checkCancellation()
                let targetSeconds = min(rememberedTime, max(0, composition.duration - 0.05))
                // Render the target frame from the *new* composition before the
                // player swap. Until this background decode finishes the old item
                // keeps playing normally; once the swap happens the short-lived
                // cover already shows correct post-edit content rather than a
                // stale pre-edit frame.
                // The image is immutable after creation; the small box makes that
                // intentional transfer explicit instead of relying on non-sendable
                // Task result plumbing that becomes an error in Swift 6 mode.
                let freezeFrameImage = await Task.detached(priority: .userInitiated) {
                    SendableNSImageBox(image: await renderCompositionFreezeFrame(
                        asset: composition.asset,
                        videoComposition: composition.videoComposition,
                        time: CMTime(seconds: targetSeconds, preferredTimescale: 600)
                    ))
                }.value.image
                await MainActor.run {
                    guard generation == compositionGeneration else { return }
                    compositionRefreshInFlight = false
                    let item = AVPlayerItem(asset: composition.asset)
                    item.videoComposition = composition.videoComposition
                    item.audioMix = composition.audioMix
                    let targetTime = targetSeconds
                    if rememberedTime > 0 {
                        // Prime the item before the atomic player swap. Replacing
                        // at time zero and seeking afterward can otherwise show a
                        // one-frame black/startup flash after structural edits such
                        // as healing or reordering clips.
                        item.seek(to: CMTime(seconds: targetTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
                    }
                    lastCompositionCacheKey = cacheKey
                    // A successful build supersedes stale composition/load errors
                    // from an earlier damaged or still-probed media state.
                    lastError = nil
                    compositionFreezeFrame = freezeFrameImage
                    player.replaceCurrentItem(with: item)
                    duration = composition.duration
                    compositionOutputSize = composition.outputSize
                    compositionNaturalVideoSize = composition.naturalVideoSize
                    if rememberedTime > 0 {
                        seek(targetTime)
                    }
                    if wasPlaying {
                        player.play()
                        isPlaying = true
                    }
                    clearCompositionFreezeFrameWhenReady(item, generation: generation)
                }
            } catch is CancellationError {
                // A newer edit superseded this build. Cancellation is expected
                // during rapid timeline manipulation and must not surface as an error.
            } catch {
                await MainActor.run {
                    if generation == compositionGeneration {
                        compositionRefreshInFlight = false
                    }
                    lastError = error.localizedDescription
                }
            }
        }
    }


    private func compositionCacheDocument(for document: ProjectDocument) -> ProjectDocument {
        var normalized = document
        // The preview cache key must describe only data that can alter the
        // rendered composition. Recording HUD/device choices, teleprompter
        // text, analysis thresholds and delivery-only encoder flags otherwise
        // invalidated the player on every inspector keystroke even though their
        // output pixels and audio graph were unchanged.
        normalized.transcript = []
        var settings = normalized.settings
        settings.microphoneDeviceID = ""
        settings.cameraDeviceID = ""
        settings.cameraEnabled = false
        settings.recordingMode = .display
        settings.recordingDisplayID = 0
        settings.recordingWindowID = 0
        settings.recordingAreaX = 0
        settings.recordingAreaY = 0
        settings.recordingAreaWidth = 1
        settings.recordingAreaHeight = 1
        settings.speakerNotes = ""
        settings.speakerNotesShown = true
        settings.recordingControlsShown = true
        settings.recordingAreaCoverShown = true
        settings.recordingCountdownSeconds = 0
        settings.recordingFrameRate = 0
        settings.recordingResolutionScale = 0
        settings.recordingCodec = ""
        settings.recordingQuality = 0
        settings.recordingDurationLimit = 0
        settings.pushToTalkEnabled = false
        settings.pushToTalkKeyCode = 0
        settings.semanticUIElementCaptureEnabled = false
        settings.autoZoomSensitivity = 0
        settings.autoZoomPreferredScale = 0
        settings.hideDesktopContent = false
        settings.hideAppWhileRecording = false
        settings.enhanceAudio = false
        settings.audioLoudnessNormalizationEnabled = false
        settings.audioLoudnessTargetLUFS = 0
        settings.audioNoiseReductionStrength = 0
        settings.pauseTighteningThresholdDB = 0
        settings.pauseTighteningMinimumDuration = 0
        settings.pauseTighteningPadding = 0
        settings.exportCodec = ""
        settings.exportEncoder = ""
        settings.exportQuality = ""
        settings.exportBitrateMbps = 0
        settings.exportAudioBitrateKbps = 0
        settings.exportKeyframeSeconds = 0
        settings.exportHardwareAcceleration = false
        settings.exportGIFLoop = false
        settings.exportChaptersEnabled = false
        settings.exportPreset = ""
        settings.visualPreset = ""
        normalized.settings = settings
        return normalized
    }

    private func compositionMediaRevision(for document: ProjectDocument) -> String {
        var paths = Set(document.clips.map(\.mediaPath) + document.audioSegments.map(\.mediaPath))
        for optionalPath in [document.settings.backgroundImagePath, document.settings.colorLUTPath, document.settings.cursorCustomImagePath, document.settings.clickSoundCustomPath] {
            if let optionalPath, !optionalPath.isEmpty { paths.insert(optionalPath) }
        }
        return paths.sorted().map { path in
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            return "\(path)#\(modified)#\(size)"
        }.joined(separator: "|")
    }

    private func clearCompositionFreezeFrameWhenReady(_ item: AVPlayerItem, generation: Int) {
        guard compositionFreezeFrame != nil else { return }
        Task { @MainActor in
            var ready = false
            for _ in 0..<80 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard generation == compositionGeneration else { return }
                if item.status == .readyToPlay {
                    ready = true
                    break
                }
            }
            // Ready-to-play means asset state is available, not necessarily that
            // the first composited frame has reached the display. Keep the still
            // for a couple of frame intervals after readiness, then remove it.
            try? await Task.sleep(nanoseconds: ready ? 90_000_000 : 0)
            guard generation == compositionGeneration else { return }
            compositionFreezeFrame = nil
        }
    }

    private func analyzeWaveformIfNeeded() {
        guard let mediaURL, waveformMediaPath != mediaURL.path else { return }
        waveformMediaPath = mediaURL.path
        waveformSamples = []
        Task {
            do {
                let samples = try await WaveformAnalyzer.analyze(url: mediaURL)
                await MainActor.run {
                    if self.waveformMediaPath == mediaURL.path {
                        self.waveformSamples = samples
                    }
                }
            } catch {
                await MainActor.run {
                    if self.waveformMediaPath == mediaURL.path {
                        self.waveformSamples = []
                    }
                }
            }
        }
    }

    func togglePlayback() {
        Self.playbackToggleCount += 1
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            // Once the playhead reaches the end, the transport's next play
            // should behave like every mainstream editor and restart the
            // composition instead of producing a silent zero-length playback.
            if currentTime >= max(0, duration - 0.08) {
                seek(0)
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(_ seconds: Double) {
        // Zero-tolerance H.264 seeks can block for multiple frames on older or
        // virtualized GPUs, making arrow stepping and scrubbing feel broken.
        // A half-frame window at 120 fps is visually exact for editor playback
        // while letting AVFoundation decode from the nearest practical sample.
        let tolerance = CMTime(seconds: 1.0 / 120.0, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
        currentTime = seconds
    }

    func selectRecordingArea() {
        AreaSelector.select(showCover: settings.recordingAreaCoverShown) { rect in
            Task { @MainActor in
                guard let rect else {
                    self.statusMessage = "Area selection canceled."
                    return
                }
                self.settings.recordingMode = .area
                self.settings.recordingAreaX = Double(rect.minX)
                self.settings.recordingAreaY = Double(rect.minY)
                self.settings.recordingAreaWidth = Double(rect.width)
                self.settings.recordingAreaHeight = Double(rect.height)
                self.statusMessage = "Recording area selected."
            }
        }
    }

    private func fetchCapturableWindows() async throws -> [CapturableWindowInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownBundle = Bundle.main.bundleIdentifier
        let displayBounds = CGDisplayBounds(CGMainDisplayID())
        return content.windows.compactMap { window in
            guard window.owningApplication?.bundleIdentifier != ownBundle else { return nil }
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let owner = window.owningApplication?.applicationName ?? "Window"
            guard !title.isEmpty || !owner.isEmpty else { return nil }
            return CapturableWindowInfo(
                id: window.windowID,
                title: title.isEmpty ? owner : title,
                ownerName: owner,
                x: Double((window.frame.minX - displayBounds.minX) / displayBounds.width),
                y: Double((window.frame.minY - displayBounds.minY) / displayBounds.height),
                width: Double(window.frame.width / displayBounds.width),
                height: Double(window.frame.height / displayBounds.height)
            )
        }
    }

    private func fetchCapturableDisplays() async throws -> [CapturableDisplayInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.map { display in
            CapturableDisplayInfo(id: display.displayID, name: "Display \(display.displayID)", width: display.width, height: display.height)
        }
    }

    private func fetchCaptureDevices() -> (microphones: [CapturableDeviceInfo], cameras: [CapturableDeviceInfo]) {
        let audioSession = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        let videoSession = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external], mediaType: .video, position: .unspecified)
        return (
            audioSession.devices.map { CapturableDeviceInfo(id: $0.uniqueID, name: $0.localizedName, mediaType: "audio") },
            videoSession.devices.map { CapturableDeviceInfo(id: $0.uniqueID, name: $0.localizedName, mediaType: "video") }
        )
    }

    func refreshRecordingInputs() {
        let devices = fetchCaptureDevices()
        availableMicrophones = devices.microphones
        availableCameras = devices.cameras
        Task {
            do {
                let windows = try await fetchCapturableWindows()
                let displays = try await fetchCapturableDisplays()
                await MainActor.run {
                    availableWindows = windows
                    availableDisplays = displays
                    suppressesDirtyTracking = true
                    if settings.recordingDisplayID == 0, let first = displays.first {
                        settings.recordingDisplayID = first.id
                    }
                    if settings.recordingWindowID == 0, let first = windows.first {
                        settings.recordingWindowID = first.id
                    }
                    suppressesDirtyTracking = false
                    if mediaURL == nil && projectURL == nil {
                        statusMessage = "Found \(windows.count) capturable windows."
                    }
                }
            } catch {
                // Source enumeration can require Screen Recording permission. Do not open a
                // blocking error modal merely because the app launched; the explicit record
                // action surfaces the same error at the moment the user needs to fix it.
                await MainActor.run {
                    if mediaURL == nil && projectURL == nil {
                        statusMessage = "Screen source access is not available yet."
                    }
                }
            }
        }
    }

    func makeCameraPreviewLayer() -> AVCaptureVideoPreviewLayer? {
        recorder.makeCameraPreviewLayer()
    }

    private func setDockHiddenDuringRecording(_ hidden: Bool) {
        NSApplication.shared.setActivationPolicy(hidden ? .accessory : .regular)
        if !hidden {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private func captureDevicePermissionWarning(mediaType: AVMediaType, label: String, hasDevice: Bool) async -> String? {
        guard hasDevice else { return "\(label) device was not found; recording continues without it." }
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return nil
        case .notDetermined:
            // Ask before countdown/capture so the privacy modal itself is never
            // captured and the user makes an explicit trust decision up front.
            let granted = await AVCaptureDevice.requestAccess(for: mediaType)
            return granted ? nil : "\(label) permission was denied; recording continues without it."
        case .denied, .restricted:
            return "\(label) permission is denied; recording continues without it."
        @unknown default:
            return "\(label) permission is unavailable; recording continues without it."
        }
    }

    func toggleRecording() {
        Task {
            if isPreparingRecording {
                cancelRecordingPreparation = true
                return
            }
            if isRecording {
                guard !isStoppingRecording else { return }
                isStoppingRecording = true
                do {
                    let interactionStartTime = interactionRecorder.startTimestamp
                    let url = try await recorder.stop()
                    var recordedEvents = interactionRecorder.stop()
                    if let captureStart = recorder.captureStartUptime, captureStart > interactionStartTime {
                        let offset = captureStart - interactionStartTime
                        recordedEvents = recordedEvents.map { event in
                            var copy = event
                            copy.time = max(0, event.time - offset)
                            return copy
                        }
                    }
                    isRecording = false
                    isRecordingPaused = false
                    recordingStartedAt = nil
                    recordingInputWarnings = []
                    recordingCountdownRemaining = 0
                    stopRecordingDrawing()
                    RecordingControlPanelController.shared.hide()
                    setDockHiddenDuringRecording(false)
                    clearRecoveryMetadata()
                    statusMessage = "Recording captured."
                    showQuickExport = true
                    isStoppingRecording = false
                    loadMedia(url, recordedInteractionEvents: normalizeRecordedInteractions(recordedEvents))
                } catch {
                    isStoppingRecording = false
                    isRecording = false
                    stopRecordingDrawing()
                    RecordingControlPanelController.shared.hide()
                    setDockHiddenDuringRecording(false)
                    if let partialURL = recorder.currentOutputURL,
                       FileManager.default.fileExists(atPath: partialURL.path),
                       ((try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? NSNumber)?.int64Value ?? 0) > 1024 {
                        recoverableRecordingURL = partialURL
                        statusMessage = "Recording writer failed; a partial capture is available for recovery."
                    }
                    lastError = error.localizedDescription
                }
            } else {
                do {
                    if settings.recordingMode == .window {
                        if let windows = try? await fetchCapturableWindows(), !windows.isEmpty {
                            availableWindows = windows
                            if settings.recordingWindowID == 0, let first = windows.first {
                                settings.recordingWindowID = first.id
                            }
                        }
                    }
                    isPreparingRecording = true
                    cancelRecordingPreparation = false
                    var inputWarnings: [String] = []
                    if let warning = await captureDevicePermissionWarning(mediaType: .audio, label: "Microphone", hasDevice: !availableMicrophones.isEmpty) {
                        inputWarnings.append(warning)
                    }
                    if settings.cameraEnabled,
                       let warning = await captureDevicePermissionWarning(mediaType: .video, label: "Camera", hasDevice: !availableCameras.isEmpty) {
                        inputWarnings.append(warning)
                    }
                    let inputWarningSuffix = inputWarnings.isEmpty ? "" : " " + inputWarnings.joined(separator: " ")
                    recordingInputWarnings = inputWarnings
                    if settings.recordingControlsShown || (settings.speakerNotesShown && !settings.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        RecordingControlPanelController.shared.show(state: self, hideEditor: settings.hideAppWhileRecording)
                    } else if settings.hideAppWhileRecording {
                        RecordingControlPanelController.shared.hideEditorOnly()
                    }
                    if settings.recordingCountdownSeconds > 0 {
                        for remaining in stride(from: settings.recordingCountdownSeconds, through: 1, by: -1) {
                            if cancelRecordingPreparation { break }
                            recordingCountdownRemaining = remaining
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                        }
                        recordingCountdownRemaining = 0
                    }
                    guard !cancelRecordingPreparation else {
                        isPreparingRecording = false
                        RecordingControlPanelController.shared.hide()
                        return
                    }
                    isPreparingRecording = false
                    let semanticCaptureRequested = settings.semanticUIElementCaptureEnabled
                    // Never open the Accessibility permission prompt while a capture is
                    // starting: the modal itself would become part of the recording. The
                    // Recording inspector exposes an explicit setup button instead; when
                    // permission is absent this recording degrades to normal interaction
                    // capture and pixel-hover analysis rather than ruining the take.
                    let semanticCaptureAvailable = semanticCaptureRequested && AccessibilityElementInspector.isTrusted(prompt: false)
                    let interactionCaptureStarted = interactionRecorder.start(captureSemanticUIElements: semanticCaptureAvailable)
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    recorder.onStopWithError = { [weak self] error in
                        Task { @MainActor [weak self] in
                            guard let self, self.isRecording else { return }
                            self.statusMessage = "Screen capture stopped unexpectedly. Press Stop to keep the recovered partial recording."
                            self.lastError = error.localizedDescription
                        }
                    }
                    do {
                        try await recorder.start(
                            recordMicrophone: settings.microphoneEnabled,
                            recordCamera: settings.cameraEnabled,
                            recordSystemAudio: settings.systemAudioEnabled,
                            mode: settings.recordingMode,
                            displayID: settings.recordingDisplayID,
                            windowID: settings.recordingWindowID,
                            area: CGRect(x: settings.recordingAreaX, y: settings.recordingAreaY, width: settings.recordingAreaWidth, height: settings.recordingAreaHeight),
                            showSystemCursor: !(settings.cursorEnabled && interactionCaptureStarted),
                            hideDesktopContent: settings.hideDesktopContent,
                            includeOwnEditorWindow: !settings.hideAppWhileRecording,
                            microphoneDeviceID: settings.microphoneDeviceID.isEmpty ? nil : settings.microphoneDeviceID,
                            cameraDeviceID: settings.cameraDeviceID.isEmpty ? nil : settings.cameraDeviceID,
                            frameRate: settings.recordingFrameRate,
                            resolutionScale: settings.recordingResolutionScale,
                            codec: settings.recordingCodec,
                            quality: settings.recordingQuality,
                            pushToTalkEnabled: settings.pushToTalkEnabled,
                            pushToTalkKeyCode: settings.pushToTalkKeyCode
                        )
                    } catch {
                        _ = interactionRecorder.stop()
                        throw error
                    }
                    if let recordingURL = recorder.currentOutputURL {
                        writeRecoveryMetadata(for: recordingURL)
                    }
                    recordingSessionToken += 1
                    let sessionToken = recordingSessionToken
                    isRecording = true
                    isRecordingPaused = false
                    recordingStartedAt = Date()
                    // Dock visibility follows the explicit Hide editor setting:
                    // users who intentionally keep the editor in the recording
                    // also keep normal Dock/Cmd-Tab access to it.
                    setDockHiddenDuringRecording(settings.hideAppWhileRecording)
                    let baseRecordingStatus: String
                    if interactionCaptureStarted && semanticCaptureAvailable {
                        baseRecordingStatus = "Recording screen, interactions and accessibility UI metadata…"
                    } else if interactionCaptureStarted && semanticCaptureRequested {
                        baseRecordingStatus = "Recording screen and interactions… Accessibility permission is needed for semantic UI metadata."
                    } else {
                        baseRecordingStatus = interactionCaptureStarted ? "Recording screen and interactions…" : "Recording screen… Input Monitoring permission is needed for cursor/keyboard events."
                    }
                    statusMessage = baseRecordingStatus + inputWarningSuffix
                    if settings.recordingDurationLimit > 0.5 {
                        let limit = settings.recordingDurationLimit
                        Task { [weak self] in
                            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                            await MainActor.run {
                                guard let self, self.isRecording, self.recordingSessionToken == sessionToken else { return }
                                self.statusMessage = "Timed recording finished."
                                self.toggleRecording()
                            }
                        }
                    }
                } catch {
                    isPreparingRecording = false
                    recordingCountdownRemaining = 0
                    RecordingControlPanelController.shared.hide()
                    lastError = error.localizedDescription
                    statusMessage = "Screen recording permission is required."
                }
            }
        }
    }

    func recoverInterruptedRecording() {
        guard let recoverableRecordingURL else { return }
        clearRecoveryMetadata()
        let url = recoverableRecordingURL
        self.recoverableRecordingURL = nil
        loadMedia(url)
        statusMessage = "Recovered interrupted recording."
    }

    private var recoveryMetadataURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStudioNative", isDirectory: true)
            .appendingPathComponent("interrupted-recording.json")
    }

    private func writeRecoveryMetadata(for recordingURL: URL) {
        guard let recoveryMetadataURL else { return }
        do {
            try FileManager.default.createDirectory(at: recoveryMetadataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let payload = ["path": recordingURL.path, "date": ISO8601DateFormatter().string(from: Date())]
            try JSONSerialization.data(withJSONObject: payload).write(to: recoveryMetadataURL)
        } catch {
            statusMessage = "Recording without recovery metadata."
        }
    }

    private func clearRecoveryMetadata() {
        guard let recoveryMetadataURL else { return }
        try? FileManager.default.removeItem(at: recoveryMetadataURL)
    }

    private func detectRecoverableRecording() {
        guard let recoveryMetadataURL,
              let data = try? Data(contentsOf: recoveryMetadataURL),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = payload["path"] as? String,
              FileManager.default.fileExists(atPath: path),
              ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0) > 1024 else { return }
        recoverableRecordingURL = URL(fileURLWithPath: path)
    }

    func cancelRecording() {
        guard isRecording else { return }
        Task {
            await recorder.cancel()
            _ = interactionRecorder.stop()
            clearRecoveryMetadata()
            isRecording = false
            isRecordingPaused = false
            recordingStartedAt = nil
            recordingInputWarnings = []
            stopRecordingDrawing()
            RecordingControlPanelController.shared.hide()
            setDockHiddenDuringRecording(false)
            statusMessage = "Recording canceled."
        }
    }

    func restartRecording() {
        guard isRecording else { return }
        Task {
            await recorder.cancel()
            _ = interactionRecorder.stop()
            clearRecoveryMetadata()
            isRecording = false
            isRecordingPaused = false
            recordingStartedAt = nil
            recordingInputWarnings = []
            stopRecordingDrawing()
            RecordingControlPanelController.shared.hide()
            setDockHiddenDuringRecording(false)
            toggleRecording()
        }
    }

    func addRecordingMarker() {
        guard isRecording else { return }
        interactionRecorder.recordMarker()
        statusMessage = "Marker added."
    }

    func setRecordingDrawingTool(_ tool: RecordingDrawingTool) {
        guard isRecording, !isRecordingPaused else { return }
        recordingDrawingTool = recordingDrawingTool == tool ? .none : tool
        DrawingOverlayController.shared.show(tool: recordingDrawingTool, recorder: interactionRecorder)
        statusMessage = recordingDrawingTool == .none ? "Capture drawing disabled." : "\(recordingDrawingTool.label) drawing enabled."
    }

    func clearRecordingDrawings() {
        guard isRecording else { return }
        DrawingOverlayController.shared.clear()
        statusMessage = "Capture drawings cleared."
    }

    func undoRecordingDrawing() {
        guard isRecording else { return }
        statusMessage = DrawingOverlayController.shared.undo() ? "Last capture drawing removed." : "No capture drawing to undo."
    }

    private func stopRecordingDrawing() {
        recordingDrawingTool = .none
        DrawingOverlayController.shared.hide()
    }

    private func normalizeRecordedInteractions(_ events: [InteractionEvent]) -> [InteractionEvent] {
        var regionX = 0.0
        var regionY = 0.0
        var regionWidth = 1.0
        var regionHeight = 1.0
        switch settings.recordingMode {
        case .display:
            return events
        case .area:
            regionX = settings.recordingAreaX
            regionY = settings.recordingAreaY
            regionWidth = settings.recordingAreaWidth
            regionHeight = settings.recordingAreaHeight
        case .window:
            guard let window = availableWindows.first(where: { $0.id == settings.recordingWindowID }) else { return events }
            regionX = window.x
            regionY = window.y
            regionWidth = window.width
            regionHeight = window.height
        }
        guard regionWidth > 0.001, regionHeight > 0.001 else { return events }
        return events.map { event in
            var copy = event
            copy.x = min(1, max(0, (event.x - regionX) / regionWidth))
            copy.y = min(1, max(0, (event.y - regionY) / regionHeight))
            copy.endX = min(1, max(0, (event.endX - regionX) / regionWidth))
            copy.endY = min(1, max(0, (event.endY - regionY) / regionHeight))
            copy.points = event.points.map { point in
                NormalizedPoint(
                    x: min(1, max(0, (point.x - regionX) / regionWidth)),
                    y: min(1, max(0, (point.y - regionY) / regionHeight))
                )
            }
            return copy
        }
    }

    func toggleRecordingPause() {
        guard isRecording else { return }
        isRecordingPaused.toggle()
        recorder.setPaused(isRecordingPaused)
        interactionRecorder.setPaused(isRecordingPaused)
        if isRecordingPaused {
            DrawingOverlayController.shared.show(tool: .none, recorder: interactionRecorder)
        } else {
            DrawingOverlayController.shared.show(tool: recordingDrawingTool, recorder: interactionRecorder)
        }
        statusMessage = isRecordingPaused ? "Recording paused." : "Recording resumed."
    }

    private func registerRecentProject(_ url: URL) {
        let path = url.path
        recentProjectPaths.removeAll { $0 == path }
        recentProjectPaths.insert(path, at: 0)
        recentProjectPaths = Array(recentProjectPaths.prefix(10))
        UserDefaults.standard.set(recentProjectPaths, forKey: "recentProjectPaths")
    }

    func openProject(at url: URL) {
        // Validate cheaply before the discard-unsaved prompt: obviously invalid
        // files should not scare the user with a data-loss confirmation for an
        // action that cannot succeed anyway.
        let mediaExtensions: Set<String> = ["mov", "mp4", "m4v", "webm", "avi", "mkv"]
        let ext = url.pathExtension.lowercased()
        let looksLikeProject = url.hasDirectoryPath || ext == "openstudio" || ext == "json" || ext.isEmpty
        if !mediaExtensions.contains(ext) && !looksLikeProject {
            lastError = "\(url.lastPathComponent) is not a valid Open Studio project package. Use Import for video files."
            return
        }
        guard confirmDiscardingUnsavedChanges() else { return }
        // Users understandably treat Open and Import interchangeably. Route
        // video files to the media importer instead of failing with a raw
        // JSON decoding error, and report non-project files in plain language.
        if !url.hasDirectoryPath, mediaExtensions.contains(ext) {
            loadMedia(url)
            return
        }
        do {
            let document = try ProjectStore.load(from: url)
            apply(document: document, projectURL: url.pathExtension == "openstudio" ? url : nil)
            hasUnsavedChanges = false
            registerRecentProject(url)
            statusMessage = "Opened \(url.lastPathComponent)"
        } catch {
            lastError = "\(url.lastPathComponent) is not a valid Open Studio project package. Use Import for video files."
        }
    }

    func saveProject() {
        guard canEdit else { return }
        // Save means overwrite when a project package already exists. Presenting a Save As
        // panel every time is not merely inconvenient: because `.openstudio` is a directory
        // package, the panel can default inside the open package and invite nested projects.
        if let projectURL {
            do {
                try ProjectStore.save(document: currentDocument(), to: projectURL)
                hasUnsavedChanges = false
                registerRecentProject(projectURL)
                statusMessage = "Saved \(projectURL.lastPathComponent)"
            } catch {
                lastError = error.localizedDescription
            }
            return
        }
        saveProjectAs()
    }

    func saveProjectAs() {
        guard canEdit else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = []
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? mediaURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".openstudio"
        panel.directoryURL = projectURL?.deletingLastPathComponent() ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension != "openstudio" {
            url.deletePathExtension()
            url.appendPathExtension("openstudio")
        }
        do {
            try ProjectStore.save(document: currentDocument(), to: url)
            projectURL = url
            hasUnsavedChanges = false
            registerRecentProject(url)
            statusMessage = "Saved \(url.lastPathComponent)"
        } catch {
            lastError = error.localizedDescription
        }
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.allowedContentTypes = []
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(at: url)
    }

    func undo() {
        guard let document = undoStack.popLast() else { return }
        redoStack.append(currentDocument())
        canUndo = !undoStack.isEmpty
        canRedo = true
        apply(document: document, projectURL: projectURL, preserveTime: true)
        statusMessage = "Undone."
    }

    func redo() {
        guard let document = redoStack.popLast() else { return }
        undoStack.append(currentDocument())
        canUndo = true
        canRedo = !redoStack.isEmpty
        apply(document: document, projectURL: projectURL, preserveTime: true)
        statusMessage = "Redone."
    }

    /// Continuous structural clip/overlap edits checkpoint once at gesture
    /// start and remap timeline-timed overlays once at gesture end. Remapping
    /// every live slider tick would make captions/cards chase the thumb
    /// nonlinearly; using the original baseline preserves predictable ripple
    /// synchronization while undo still returns exactly to the pre-gesture document.
    func beginClipTimingGesture(clipID: UUID) {
        guard clipTimingGestureBaselines[clipID] == nil else { return }
        checkpoint()
        clipTimingGestureBaselines[clipID] = clips
    }

    func endClipTimingGesture(clipID: UUID) {
        guard let baseline = clipTimingGestureBaselines.removeValue(forKey: clipID) else { return }
        remapPlaybackTimedElementsForClipTimingChange(from: baseline)
        refreshComposition(preserveTime: true)
    }

    func beginClipOverlapGesture(clipID: UUID) {
        checkpoint()
        overlapGestureBaselines[clipID] = clips
    }

    func endClipOverlapGesture(clipID: UUID) {
        guard let baseline = overlapGestureBaselines.removeValue(forKey: clipID) else { return }
        remapPlaybackTimedElementsForClipTimingChange(from: baseline)
        refreshComposition(preserveTime: true)
    }

    private func checkpoint() {
        guard canEdit else { return }
        undoStack.append(currentDocument())
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
        canUndo = true
        canRedo = false
        hasUnsavedChanges = true
    }

    private func confirmDiscardingUnsavedChanges() -> Bool {
        // Automatic capture-source discovery may normalize recording preferences before a
        // project exists. Preference normalization alone is not user content, so an empty
        // launch never needs a data-loss warning.
        guard hasUnsavedChanges, canEdit else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "The current project has edits that have not been saved to an .openstudio package. Importing or opening another project will replace them."
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func addZoom() {
        guard duration > 0 else { return }
        checkpoint()
        let start = min(max(currentTime, 0), max(duration - 0.2, 0))
        zooms.append(ZoomSegment(start: start, end: min(start + 2.5, duration), scale: 1.8))
        zooms.sort { $0.start < $1.start }
        refreshComposition()
    }

    func removeZoom(_ id: UUID) {
        checkpoint()
        zooms.removeAll { $0.id == id }
        refreshComposition()
    }

    func addCameraLayout() {
        guard duration > 0 else { return }
        checkpoint()
        let start = min(max(currentTime, 0), max(duration - 0.2, 0))
        cameraLayouts.append(CameraLayout(start: start, end: min(start + 4, duration)))
        cameraLayouts.sort { $0.start < $1.start }
        refreshComposition()
    }

    func addMask() {
        guard duration > 0 else { return }
        checkpoint()
        let start = min(max(currentTime, 0), max(duration - 0.2, 0))
        masks.append(MaskSegment(start: start, end: min(start + 4, duration)))
        masks.sort { $0.start < $1.start }
        refreshComposition()
    }

    func addShortcutOverlay() {
        guard canEdit else { return }
        checkpoint()
        // Clamp the start so the overlay never becomes a zero-duration segment
        // when the playhead sits at (or beyond) the end of the timeline.
        let start = min(max(0, currentTime), max(0, duration - 1.2))
        shortcuts.append(ShortcutOverlay(start: start, end: min(duration, start + 1.2), keys: "⌘ K"))
        statusMessage = "Keyboard overlay added."
        refreshComposition()
    }

    func generateShortcutOverlays() {
        let generated = interactionEvents.compactMap { event -> ShortcutOverlay? in
            guard event.type == .keyDown, let keys = event.keys, !keys.isEmpty else { return nil }
            return ShortcutOverlay(start: max(0, event.time - 0.08), end: min(duration, event.time + 1.15), keys: keys)
        }
        guard !generated.isEmpty else {
            statusMessage = "No recorded keyboard events are available."
            return
        }
        checkpoint()
        shortcuts = generated
        statusMessage = "Generated \(generated.count) keyboard overlays."
        refreshComposition()
    }

    func addCaption() {
        guard duration > 0 else { return }
        checkpoint()
        let start = min(max(currentTime, 0), max(duration - 0.2, 0))
        captions.append(CaptionSegment(start: start, end: min(start + 3, duration), text: "New caption"))
        captions.sort { $0.start < $1.start }
        // Manually adding a caption is unambiguous intent to see captions;
        // silently keeping the master toggle off makes the add look broken.
        if !settings.captionsEnabled {
            settings.captionsEnabled = true
        }
        refreshComposition()
    }

    func addShortcutOverlay(keys: String) {
        guard duration > 0, !keys.isEmpty else { return }
        checkpoint()
        let start = min(max(currentTime, 0), max(duration - 0.2, 0))
        shortcuts.append(ShortcutOverlay(start: start, end: min(start + 1.4, duration), keys: keys))
        shortcuts.sort { $0.start < $1.start }
        refreshComposition()
    }

    func addCursorSegment(hidden: Bool = false) {
        guard duration > 0 else { return }
        checkpoint()
        let start = min(max(currentTime, 0), max(duration - 0.2, 0))
        cursorSegments.append(CursorSegment(start: start, end: min(start + 2.5, duration), hidden: hidden, scale: hidden ? 1 : 1.35))
        cursorSegments.sort { $0.start < $1.start }
        refreshComposition()
    }

    func splitClipAtPlayhead() {
        splitClip(at: currentTime)
    }

    /// Splits a clip at a direct-manipulation position inside its visible
    /// timeline block. Context menus cannot reliably ask SwiftUI for the
    /// original secondary-click coordinate, so the clip view continuously
    /// tracks its local hover fraction and passes the last known value here.
    func splitClip(clipID: UUID, atFraction fraction: Double) {
        let clampedFraction = max(0, min(1, fraction))
        guard let range = TimelineMapper.ranges(for: clips).first(where: { $0.clip.id == clipID }) else { return }
        selectClip(clipID)
        splitClip(at: range.start + (range.end - range.start) * clampedFraction)
    }

    func splitClip(at playbackTime: Double) {
        guard let selected = TimelineMapper.sourceTime(at: playbackTime, in: clips),
              let index = clips.firstIndex(where: { $0.id == selected.clip.id }) else { return }
        let clip = clips[index]
        let splitSource = selected.sourceTime
        guard splitSource > clip.sourceStart + 0.05, splitSource < clip.sourceEnd - 0.05 else { return }
        checkpoint()
        var left = clip
        var right = clip
        left.id = UUID()
        right.id = UUID()
        left.sourceEnd = splitSource
        right.sourceStart = splitSource
        // The outgoing transition belongs to the original end of the media, not
        // to the newly created internal cut. Keep it on the right-hand remainder.
        left.overlapAfter = 0
        left.transitionAfter = nil
        left.transitionDurationAfter = nil
        clips.replaceSubrange(index...index, with: [left, right])
        selectedClipID = right.id
        statusMessage = "Clip split at \(formatTime(playbackTime))"
        refreshComposition()
    }

    func duplicateClip(_ id: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        let insertionTime = TimelineMapper.ranges(for: clips)[index].end
        let oldDuration = TimelineMapper.duration(for: clips)
        var document = currentDocument()
        guard let duplicateID = document.duplicateClip(at: index) else { return }
        let delta = TimelineMapper.duration(for: document.clips) - oldDuration
        clips = document.clips
        zooms = document.zooms
        cameraLayouts = document.cameraLayouts
        masks = document.masks
        captions = document.captions
        titleCards = document.titleCards
        annotations = document.annotations
        shortcuts = document.shortcuts
        cursorSegments = document.cursorSegments
        audioSegments = document.audioSegments
        if currentTime >= insertionTime {
            currentTime = max(0, currentTime + delta)
        }
        selectedClipID = duplicateID
        statusMessage = "Clip duplicated"
        refreshComposition()
    }

    func deleteClip(_ id: UUID) {
        guard clips.count > 1, let index = clips.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        let deletedRange = TimelineMapper.ranges(for: clips)[index]
        let oldDuration = TimelineMapper.duration(for: clips)
        var document = currentDocument()
        guard document.removeClip(at: index) else { return }
        let delta = TimelineMapper.duration(for: document.clips) - oldDuration
        clips = document.clips
        zooms = document.zooms
        cameraLayouts = document.cameraLayouts
        masks = document.masks
        captions = document.captions
        titleCards = document.titleCards
        annotations = document.annotations
        shortcuts = document.shortcuts
        cursorSegments = document.cursorSegments
        audioSegments = document.audioSegments
        if currentTime >= deletedRange.end {
            currentTime = max(0, currentTime + delta)
        } else if currentTime >= deletedRange.start {
            currentTime = deletedRange.start
        }
        if selectedClipID == id {
            let replacementIndex = min(index, max(0, clips.count - 1))
            selectedClipID = clips.indices.contains(replacementIndex) ? clips[replacementIndex].id : nil
        }
        statusMessage = "Clip removed"
        refreshComposition()
    }

    func moveClip(_ id: UUID, by offset: Int) {
        selectClip(id)
        moveSelectedClip(by: offset)
    }

    func mergeClipWithNext(_ id: UUID) {
        selectClip(id)
        mergeSelectedWithNext()
    }

    func mergeSelectedWithNext() {
        guard let selectedClipID,
              let index = clips.firstIndex(where: { $0.id == selectedClipID }),
              index + 1 < clips.count else { return }
        let first = clips[index]
        let second = clips[index + 1]
        guard first.mediaPath == second.mediaPath,
              abs(first.sourceEnd - second.sourceStart) < 0.03,
              abs(first.speed - second.speed) < 0.01 else {
            statusMessage = "Only adjacent cuts from the same media can be healed."
            return
        }
        checkpoint()
        var merged = first
        merged.id = UUID()
        merged.sourceEnd = second.sourceEnd
        // Healing removes the internal boundary. Any overlap/custom transition
        // after the second clip is still the outgoing edge of the healed clip.
        merged.overlapAfter = second.overlapAfter
        merged.transitionAfter = second.transitionAfter
        merged.transitionDurationAfter = second.transitionDurationAfter
        clips.replaceSubrange(index...(index + 1), with: [merged])
        self.selectedClipID = merged.id
        statusMessage = "Cut healed"
        refreshComposition()
    }

    private func clampedOverlayRange(start: Double, end: Double) -> (start: Double, end: Double) {
        let minimum = min(0.12, max(0.05, duration / 100))
        let upper = max(minimum, duration)
        let first = max(0, min(start, upper - minimum))
        let second = max(first + minimum, min(end, upper))
        return (first, second)
    }

    private func applyZoomTiming(id: UUID, start: Double, end: Double) {
        guard let index = zooms.firstIndex(where: { $0.id == id }) else { return }
        let range = clampedOverlayRange(start: start, end: end)
        zooms[index].start = range.start
        zooms[index].end = range.end
        zooms.sort { $0.start < $1.start }
    }

    private func applyCameraTiming(id: UUID, start: Double, end: Double) {
        guard let index = cameraLayouts.firstIndex(where: { $0.id == id }) else { return }
        let range = clampedOverlayRange(start: start, end: end)
        cameraLayouts[index].start = range.start
        cameraLayouts[index].end = range.end
        cameraLayouts.sort { $0.start < $1.start }
    }

    private func applyMaskTiming(id: UUID, start: Double, end: Double) {
        guard let index = masks.firstIndex(where: { $0.id == id }) else { return }
        let range = clampedOverlayRange(start: start, end: end)
        masks[index].start = range.start
        masks[index].end = range.end
        masks.sort { $0.start < $1.start }
    }

    private func applyCaptionTiming(id: UUID, start: Double, end: Double) {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return }
        let range = clampedOverlayRange(start: start, end: end)
        captions[index].start = range.start
        captions[index].end = range.end
        captions.sort { $0.start < $1.start }
    }

    private func applyCursorTiming(id: UUID, start: Double, end: Double) {
        guard let index = cursorSegments.firstIndex(where: { $0.id == id }) else { return }
        let range = clampedOverlayRange(start: start, end: end)
        cursorSegments[index].start = range.start
        cursorSegments[index].end = range.end
        cursorSegments.sort { $0.start < $1.start }
    }

    func revealInspectorAnchor(_ anchor: String) {
        inspectorScrollAnchor = anchor
        inspectorScrollRequestID = UUID()
    }

    func finishOverlayTimingGesture() {
        scheduledCompositionRefresh?.cancel()
        refreshComposition()
    }

    func updateOverlayTiming(kind: String, id: UUID, start: Double, end: Double) {
        switch kind {
        case "zoom": applyZoomTiming(id: id, start: start, end: end)
        case "camera": applyCameraTiming(id: id, start: start, end: end)
        case "mask": applyMaskTiming(id: id, start: start, end: end)
        case "caption": applyCaptionTiming(id: id, start: start, end: end)
        case "cursor": applyCursorTiming(id: id, start: start, end: end)
        default: break
        }
    }

    private func overlaySnapCandidates(excluding id: UUID) -> [Double] {
        var candidates: Set<Double> = [0, duration, currentTime]
        for range in TimelineMapper.ranges(for: clips) {
            candidates.insert(range.start)
            candidates.insert(range.end)
        }
        for zoom in zooms where zoom.id != id {
            candidates.insert(zoom.start); candidates.insert(zoom.end)
        }
        for layout in cameraLayouts where layout.id != id {
            candidates.insert(layout.start); candidates.insert(layout.end)
        }
        for mask in masks where mask.id != id {
            candidates.insert(mask.start); candidates.insert(mask.end)
        }
        for caption in captions where caption.id != id {
            candidates.insert(caption.start); candidates.insert(caption.end)
        }
        for segment in cursorSegments where segment.id != id {
            candidates.insert(segment.start); candidates.insert(segment.end)
        }
        for title in titleCards where title.id != id {
            candidates.insert(title.start); candidates.insert(title.end)
        }
        for annotation in annotations where annotation.id != id {
            candidates.insert(annotation.start); candidates.insert(annotation.end)
        }
        for shortcut in shortcuts where shortcut.id != id {
            candidates.insert(shortcut.start); candidates.insert(shortcut.end)
        }
        for marker in interactionEvents where marker.type == .marker {
            candidates.insert(TimelineMapper.playbackTime(forSourceTime: marker.time, in: clips) ?? marker.time)
        }
        return candidates.filter { $0.isFinite && $0 >= 0 && $0 <= duration }.sorted()
    }

    /// Snaps one playback-time overlay edge using spatially scaled tolerance.
    /// Candidates deliberately mix clip structure, other overlays, playhead and
    /// capture markers so direct lane manipulation feels consistent with trim.
    func snapOverlayEdge(id: UUID, proposedTime: Double, threshold: Double) -> Double {
        var best: (time: Double, distance: Double)?
        for candidate in overlaySnapCandidates(excluding: id) {
            let distance = abs(candidate - proposedTime)
            if distance <= threshold, distance < (best?.distance ?? .infinity) {
                best = (candidate, distance)
            }
        }
        snappingGuideTime = best?.time
        return best?.time ?? proposedTime
    }

    /// Snaps a moving overlay range by either edge while preserving duration.
    /// Returning the original range when no candidate is close lets the caller
    /// pull through the snap zone instead of becoming permanently stuck.
    func snapMovingOverlayRange(id: UUID, start: Double, end: Double, threshold: Double) -> (start: Double, end: Double) {
        let length = end - start
        var best: (delta: Double, candidate: Double, distance: Double)?
        for candidate in overlaySnapCandidates(excluding: id) {
            for edge in [start, end] {
                let delta = candidate - edge
                let distance = abs(delta)
                if distance <= threshold, distance < (best?.distance ?? .infinity) {
                    best = (delta, candidate, distance)
                }
            }
        }
        guard let best else {
            snappingGuideTime = nil
            return (start, end)
        }
        snappingGuideTime = best.candidate
        return (start + best.delta, start + best.delta + length)
    }

    func selectClip(_ id: UUID) {
        selectedClipID = id
    }

    func beginTimelineEdit() {
        checkpoint()
    }


    private func preloadMediaDurations(for paths: [String]) {
        let missing = Array(Set(paths).filter { mediaSourceDurations[$0] == nil })
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) {
            let loaded = await loadMediaDurations(paths: missing)
            await MainActor.run {
                for (path, seconds) in loaded {
                    self.mediaSourceDurations[path] = seconds
                }
                var repaired = false
                for index in self.clips.indices {
                    let before = self.clips[index]
                    self.clampClipToAvailableMedia(&self.clips[index])
                    repaired = repaired || self.clips[index] != before
                }
                // Recovered/project-authored clips can contain source ranges
                // beyond the real media duration. Once the true duration is
                // known, repair the model and rebuild rather than leaving AV
                // composition insertion to fail on the out-of-range tail.
                if repaired {
                    self.hasUnsavedChanges = true
                    self.refreshComposition()
                }
            }
        }
    }


    func mediaDurationLimit(for clip: TimelineClip) -> Double {
        max(0.01, mediaSourceDurations[clip.mediaPath] ?? max(sourceDuration, clip.sourceEnd))
    }

    private func clampClipToAvailableMedia(_ clip: inout TimelineClip) {
        guard let limit = mediaSourceDurations[clip.mediaPath], limit.isFinite, limit > 0 else { return }
        let minimum = 0.05
        let upper = max(minimum, limit)
        clip.sourceStart = max(0, min(clip.sourceStart, upper - minimum))
        clip.sourceEnd = max(clip.sourceStart + minimum, min(clip.sourceEnd, upper))
    }

    func updateClip(_ id: UUID, mutate: (inout TimelineClip) -> Void) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        mutate(&clips[index])
        clips[index].sourceStart = max(0, clips[index].sourceStart)
        clips[index].sourceEnd = max(clips[index].sourceStart + 0.05, clips[index].sourceEnd)
        clampClipToAvailableMedia(&clips[index])
        clips[index].speed = max(0.1, min(8, clips[index].speed))
        // Trim and speed controls emit continuous values. Debouncing structural
        // rebuilds prevents a cancelled composition build per mouse-move event;
        // the final settled value still refreshes automatically.
        scheduleCompositionRefresh()
    }

    /// Snap a dragged source-time clip edge to meaningful timeline alignments.
    /// The threshold is deliberately supplied by the view in source seconds because the
    /// correct snap distance is spatial (a few pixels), not a fixed number of seconds.
    /// Candidates are intentionally semantic rather than pixel-based: playhead, zoom
    /// boundaries and capture markers. Returning the nearest candidate keeps trim edits
    /// precise while still allowing the user to pull past the snap zone.
    func snapClipEdge(clipID: UUID, proposedSourceTime: Double, threshold: Double) -> Double {
        var candidates: [(source: Double, playback: Double)] = []
        if let playhead = TimelineMapper.sourceTime(at: currentTime, in: clips), playhead.clip.id == clipID {
            candidates.append((playhead.sourceTime, currentTime))
        }
        for zoom in zooms {
            for playback in [zoom.start, zoom.end] {
                if let mapped = TimelineMapper.sourceTime(at: playback, in: clips), mapped.clip.id == clipID {
                    candidates.append((mapped.sourceTime, playback))
                }
            }
        }
        for marker in interactionEvents where marker.type == .marker {
            if let playback = TimelineMapper.playbackTime(forSourceTime: marker.time, clipID: clipID, in: clips) {
                candidates.append((marker.time, playback))
            }
        }
        var best: (source: Double, playback: Double, distance: Double)?
        for candidate in candidates {
            let distance = abs(candidate.source - proposedSourceTime)
            guard distance <= max(0.01, threshold) else { continue }
            if best == nil || distance < best!.distance {
                best = (candidate.source, candidate.playback, distance)
            }
        }
        if let best {
            snappingGuideTime = best.playback
            return best.source
        }
        snappingGuideTime = nil
        return proposedSourceTime
    }

    func clearSnappingGuide() {
        snappingGuideTime = nil
    }

    func adjustTimelineMagnification(multiplying factor: Double) {
        timelineMagnification = max(1, min(8, timelineMagnification * factor))
    }

    func reorderInsertionIndex(for clipID: UUID, proposedCenter: Double) -> Int? {
        guard let draggingIndex = clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let ranges = TimelineMapper.ranges(for: clips)
        var insertion = 0
        for (index, range) in ranges.enumerated() where index != draggingIndex {
            if proposedCenter > (range.start + range.end) / 2 {
                insertion += 1
            }
        }
        return insertion
    }

    func reorderIndicatorTime(for clipID: UUID, insertion: Int) -> Double? {
        guard let draggingIndex = clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let stationary = TimelineMapper.ranges(for: clips).enumerated().compactMap { index, range in
            index == draggingIndex ? nil : range
        }
        guard !stationary.isEmpty else { return nil }
        if insertion <= 0 { return stationary.first?.start }
        if insertion >= stationary.count { return stationary.last?.end }
        return ((stationary[insertion - 1].end) + (stationary[insertion].start)) / 2
    }

    /// Moves a clip after a direct timeline drag. The insertion index is
    /// expressed in the array after removing the dragged clip, which keeps the
    /// calculation independent of direction. Undo checkpointing happens once
    /// when the drag begins rather than on every gesture tick.
    func moveClip(_ clipID: UUID, toReorderInsertionIndex insertion: Int) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        let destination = max(0, min(insertion, clips.count - 1))
        guard destination != index else { return }
        let oldClips = clips
        let clip = clips.remove(at: index)
        clips.insert(clip, at: min(destination, clips.count))
        remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
        selectedClipID = clipID
        statusMessage = "Clip reordered"
        refreshComposition()
    }

    func canMoveSelectedClip(by offset: Int) -> Bool {
        guard let selectedClipID,
              let index = clips.firstIndex(where: { $0.id == selectedClipID }) else { return false }
        return clips.indices.contains(index + offset)
    }

    func moveSelectedClip(by offset: Int) {
        guard let selectedClipID,
              let index = clips.firstIndex(where: { $0.id == selectedClipID }) else { return }
        let destination = index + offset
        guard clips.indices.contains(destination) else { return }
        checkpoint()
        let oldClips = clips
        clips.swapAt(index, destination)
        remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
        statusMessage = "Clip moved"
        refreshComposition()
    }

    private func playbackInteractionEvents() -> [InteractionEvent] {
        interactionEvents.compactMap { event in
            guard let playbackTime = TimelineMapper.playbackTime(forSourceTime: event.time, in: clips) else { return nil }
            var copy = event
            copy.time = playbackTime
            return copy
        }
    }

    func addAnnotation(kind: AnnotationKind = .text) {
        guard canEdit else { return }
        checkpoint()
        let start = min(currentTime, max(0, duration - 0.1))
        let annotation = AnnotationSegment(
            start: start,
            end: min(duration, start + 3),
            kind: kind,
            text: kind == .text ? "Callout" : ""
        )
        annotations.append(annotation)
        annotations.sort { $0.start < $1.start }
        statusMessage = "Annotation added."
    }

    func addTitleCard(template: TitleCardTemplate = .lowerThird) {
        guard canEdit else { return }
        checkpoint()
        let start = template == .outro ? max(0, duration - 2.6) : min(currentTime, max(0, duration - 0.1))
        let end = template == .outro ? duration : min(duration, start + (template == .intro ? 2.8 : 3.2))
        let card = TitleCardSegment(
            start: start,
            end: max(start + 0.5, end),
            title: template == .outro ? "Thanks for watching" : template == .intro ? "Product walkthrough" : "Title",
            subtitle: template == .lowerThird ? "Add a concise subtitle" : "",
            template: template,
            x: template == .lowerThird ? 0.28 : 0.5,
            y: template == .lowerThird ? 0.78 : 0.5,
            size: template == .intro || template == .outro ? 1.08 : 1
        )
        titleCards.append(card)
        titleCards.sort { $0.start < $1.start }
        statusMessage = "Title card added."
    }

    func setTitleCardTemplate(_ id: UUID, _ template: TitleCardTemplate) {
        guard let index = titleCards.firstIndex(where: { $0.id == id }) else { return }
        let defaults: [(x: Double, y: Double)] = [(0.28, 0.78), (0.5, 0.5), (0.5, 0.72)]
        let current = (titleCards[index].x, titleCards[index].y)
        titleCards[index].template = template
        // Only reposition when the card still sits on a template default; a
        // user-dragged/custom position must survive template switching.
        if defaults.contains(where: { abs($0.x - current.0) < 0.001 && abs($0.y - current.1) < 0.001 }) {
            titleCards[index].x = template == .lowerThird ? 0.28 : 0.5
            titleCards[index].y = template == .lowerThird ? 0.78 : 0.5
        }
    }

    func removeTitleCard(_ id: UUID) {
        checkpoint()
        titleCards.removeAll { $0.id == id }
        // Title cards are composited output overlays rather than document-only
        // metadata. Refresh immediately so deletion cannot leave a stale rendered
        // overlay behind even though the saved/exported model is already correct.
        refreshComposition()
    }

    func updateAnnotation(_ id: UUID, _ mutate: (inout AnnotationSegment) -> Void) {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        mutate(&annotations[index])
        annotations.sort { $0.start < $1.start }
    }

    func removeAnnotation(_ id: UUID) {
        checkpoint()
        annotations.removeAll { $0.id == id }
    }

    func generateAutoZooms() {
        guard canEdit, !interactionEvents.isEmpty else {
            statusMessage = "No recorded cursor activity is available for automatic zooms."
            return
        }
        statusMessage = "Analyzing cursor, typing and pixel hover changes…"
        let mediaPath = clips.first?.mediaPath ?? mediaURL?.path
        let analysisDuration = max(duration, clips.map(\.sourceEnd).max() ?? duration)
        let sourceEvents = interactionEvents
        let currentClips = clips
        let outputDuration = duration
        let manualZooms = zooms.filter { $0.origin == .manual }
        let sensitivity = settings.autoZoomSensitivity
        let preferredScale = settings.autoZoomPreferredScale
        Task { [weak self] in
            var telemetry = sourceEvents
            // Accessibility hit-testing is the primary hover signal when available:
            // it names real controls and is immune to subtle/invisible hover styling.
            // Keep the older computer-vision analyzer as a fallback for recordings
            // captured without Accessibility permission or by inaccessible apps.
            let hasSemanticHovers = telemetry.contains { $0.type == .hover && $0.uiElement != nil }
            if let mediaPath, !hasSemanticHovers {
                let pixelHovers = (try? await CursorHoverAnalyzer.detectHoverChanges(url: URL(fileURLWithPath: mediaPath), duration: analysisDuration)) ?? []
                telemetry += pixelHovers.map {
                    InteractionEvent(
                        time: $0.time,
                        type: .hover,
                        x: $0.x,
                        y: $0.y,
                        strength: $0.controlLike ? min(1, 0.5 + $0.fillRatio * 0.5 + $0.score * 4) : 0.18
                    )
                }
            }
            let generated = AutoZoomPlanner.generate(
                events: telemetry,
                clips: currentClips,
                duration: outputDuration,
                existingZooms: manualZooms,
                options: AutoZoomPlanOptions(sensitivity: sensitivity, preferredScale: preferredScale)
            )
            await MainActor.run {
                guard let self else { return }
                if generated.isEmpty {
                    // Regeneration is not a destructive clear operation. When overlapping manual
                    // zooms or weak telemetry produce no new shots, keep prior automatic shots so
                    // one exploratory click cannot silently flatten an existing edit.
                    self.statusMessage = self.zooms.contains(where: { $0.origin == .automatic }) ? "No new automatic zoom moments were strong enough; existing automatic zooms preserved." : "No automatic zoom moments were strong enough."
                } else {
                    self.checkpoint()
                    self.zooms.removeAll { $0.origin == .automatic }
                    self.zooms.append(contentsOf: generated)
                    self.zooms.sort { $0.start < $1.start }
                    self.statusMessage = "Planned \(generated.count) automatic zoom shots."
                }
                self.refreshComposition()
            }
        }
    }

    func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        checkpoint()
        settings.backgroundImagePath = url.path
        statusMessage = "Background image selected."
        refreshComposition()
    }

    func clearBackgroundImage() {
        guard settings.backgroundImagePath != nil else { return }
        checkpoint()
        settings.backgroundImagePath = nil
        refreshComposition()
    }

    func chooseColorLUT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a .cube color LUT"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        checkpoint()
        settings.colorLUTPath = url.path
        statusMessage = "Color LUT selected."
        refreshComposition()
    }

    func chooseCustomCursorImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose cursor artwork; PNG with transparency is recommended"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        checkpoint()
        settings.cursorCustomImagePath = url.path
        statusMessage = "Custom cursor selected."
        refreshComposition()
    }

    func clearCustomCursorImage() {
        guard !settings.cursorCustomImagePath.isEmpty else { return }
        checkpoint()
        settings.cursorCustomImagePath = ""
        statusMessage = "Custom cursor cleared."
        refreshComposition()
    }

    func chooseClickSoundSample() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a short click sound sample"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        checkpoint()
        settings.clickSoundCustomPath = url.path
        statusMessage = "Custom click sound selected."
    }

    func clearClickSoundSample() {
        guard !settings.clickSoundCustomPath.isEmpty else { return }
        checkpoint()
        settings.clickSoundCustomPath = ""
        statusMessage = "Custom click sound cleared."
    }

    func measureCameraDelay() {
        guard let mediaPath = clips.first?.mediaPath ?? mediaURL?.path else {
            statusMessage = "No media is available for camera sync measurement."
            return
        }
        statusMessage = "Measuring camera/audio synchronization…"
        Task {
            do {
                let measurement = try await CameraSyncAnalyzer.measureTrackOffset(url: URL(fileURLWithPath: mediaPath))
                await MainActor.run {
                    checkpoint()
                    settings.cameraDelay = max(-0.75, min(0.75, measurement.trackOffsetSeconds))
                    statusMessage = String(format: "Camera delay set to %.0f ms using %@.", measurement.trackOffsetSeconds * 1000, measurement.method)
                    refreshComposition()
                }
            } catch {
                await MainActor.run { statusMessage = error.localizedDescription }
            }
        }
    }

    func clearColorLUT() {
        guard settings.colorLUTPath != nil else { return }
        checkpoint()
        settings.colorLUTPath = nil
        refreshComposition()
    }

    func importAudioSegment(kind: AudioSegmentKind = .music) {
        guard canEdit else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let duration = try await AVURLAsset(url: url).load(.duration).seconds
                await MainActor.run {
                    audioSegments.append(AudioSegment(
                        mediaPath: url.path,
                        sourceStart: 0,
                        sourceEnd: max(0.05, duration),
                        insertAt: min(currentTime, max(0, self.duration - 0.05)),
                        volume: kind == .music ? 0.28 : 1,
                        kind: kind
                    ))
                    statusMessage = "Added \(url.lastPathComponent)"
                    refreshComposition()
                }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    func addAudioVolumeKeyframe(segmentID: UUID) {
        guard let index = audioSegments.firstIndex(where: { $0.id == segmentID }) else { return }
        checkpoint()
        let segment = audioSegments[index]
        let segmentDuration = max(0.1, (segment.sourceEnd - segment.sourceStart) / max(0.1, segment.speed))
        let localTime = max(0, min(segmentDuration, currentTime - segment.insertAt))
        segmentInsertAutomationKey(index: index, time: localTime)
        statusMessage = "Volume automation point added at \(formatTime(localTime))"
    }

    private func segmentInsertAutomationKey(index: Int, time: Double) {
        audioSegments[index].volumeKeyframes.removeAll { abs($0.time - time) < 0.035 }
        audioSegments[index].volumeKeyframes.append(VolumeKeyframe(time: time, volume: 1))
        audioSegments[index].volumeKeyframes.sort { $0.time < $1.time }
    }

    func removeAudioVolumeKeyframe(segmentID: UUID, keyframeID: UUID) {
        guard let index = audioSegments.firstIndex(where: { $0.id == segmentID }) else { return }
        checkpoint()
        audioSegments[index].volumeKeyframes.removeAll { $0.id == keyframeID }
        statusMessage = "Volume automation point removed"
    }

    func clearAudioVolumeAutomation(segmentID: UUID) {
        guard let index = audioSegments.firstIndex(where: { $0.id == segmentID }), !audioSegments[index].volumeKeyframes.isEmpty else { return }
        checkpoint()
        audioSegments[index].volumeKeyframes.removeAll()
        statusMessage = "Volume automation cleared"
    }

    func toggleVoiceoverRecording() {
        guard canEdit else { return }
        if isRecordingVoiceover {
            guard let url = voiceoverRecorder.finish() else {
                isRecordingVoiceover = false
                return
            }
            isRecordingVoiceover = false
            Task {
                do {
                    let length = try await AVURLAsset(url: url).load(.duration).seconds
                    await MainActor.run {
                        checkpoint()
                        audioSegments.append(AudioSegment(
                            mediaPath: url.path,
                            sourceStart: 0,
                            sourceEnd: max(0.05, length),
                            insertAt: min(currentTime, max(0, duration - 0.05)),
                            volume: 1,
                            kind: .voiceover
                        ))
                        statusMessage = "Voiceover recorded."
                        refreshComposition()
                    }
                } catch {
                    await MainActor.run { lastError = error.localizedDescription }
                }
            }
            return
        }
        do {
            try voiceoverRecorder.start()
            isRecordingVoiceover = true
            statusMessage = "Recording voiceover…"
        } catch {
            lastError = error.localizedDescription
        }
    }

    func tightenPauses() {
        guard let mediaURL, clips.allSatisfy({ $0.mediaPath == mediaURL.path }) else {
            statusMessage = "Pause tightening currently needs clips from one source media file."
            return
        }
        statusMessage = "Detecting silent pauses…"
        Task {
            do {
                let silence = try await AudioAnalysisEngine.detectSilence(url: mediaURL, thresholdDB: settings.pauseTighteningThresholdDB, minimumDuration: settings.pauseTighteningMinimumDuration)
                await MainActor.run {
                    let updated = AudioAnalysisEngine.clipsByRemovingSilence(from: clips, silence: silence, padding: settings.pauseTighteningPadding)
                    guard updated != clips else {
                        statusMessage = "No removable pauses detected."
                        return
                    }
                    checkpoint()
                    let removedDuration = max(0, TimelineMapper.duration(for: clips) - TimelineMapper.duration(for: updated))
                    clips = updated
                    captions = playbackCaptions(from: transcript)
                    selectedClipID = clips.first?.id
                    statusMessage = String(format: "Tightened %d pauses, removed %.1fs into %d clips.", silence.count, removedDuration, updated.count)
                    refreshComposition(preserveTime: false)
                }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    func regenerateCaptionsFromTranscript() {
        guard !transcript.isEmpty else { return }
        checkpoint()
        captions = playbackCaptions(from: transcript)
        settings.captionsEnabled = true
        statusMessage = "Captions regenerated."
        refreshComposition()
    }

    func exportSRT() {
        guard !transcript.isEmpty else {
            statusMessage = "Transcribe the project before exporting SRT."
            return
        }
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: "srt") {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? mediaURL?.deletingPathExtension().lastPathComponent ?? "captions") + ".srt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let srt = SRTExporter.makeSRT(transcript: transcript, clips: clips, duration: sourceDuration)
            try srt.write(to: url, atomically: true, encoding: .utf8)
            statusMessage = "SRT exported."
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeFillerWords() {
        guard let mediaURL, clips.allSatisfy({ $0.mediaPath == mediaURL.path }) else {
            statusMessage = "Filler removal currently needs clips from one source media file."
            return
        }
        let fillers: Set<String> = ["um", "uh", "er", "erm", "hmm", "ah", "like", "basically", "actually", "ну", "эм", "ээ", "типа", "короче"]
        let ranges = transcript.compactMap { word -> SilenceRange? in
            let normalized = word.word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            guard fillers.contains(normalized), word.end > word.start else { return nil }
            return SilenceRange(start: word.start - 0.03, end: word.end + 0.03)
        }
        guard !ranges.isEmpty else {
            statusMessage = "No filler words detected."
            return
        }
        let updated = AudioAnalysisEngine.clipsByRemovingRanges(from: clips, ranges: ranges, padding: 0, minimumRemoval: 0.03)
        guard updated != clips else {
            statusMessage = "No removable filler words detected."
            return
        }
        checkpoint()
        clips = updated
        transcript.removeAll { word in
            let normalized = word.word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            return fillers.contains(normalized)
        }
        captions = playbackCaptions(from: transcript)
        selectedClipID = clips.first?.id
        statusMessage = "Removed \(ranges.count) filler words."
        refreshComposition(preserveTime: false)
    }

    private func playbackMasks(from sourceMasks: [MaskSegment]) -> [MaskSegment] {
        var output: [MaskSegment] = []
        for mask in sourceMasks {
            for clip in clips {
                let sourceStart = max(mask.start, clip.sourceStart)
                let sourceEnd = min(mask.end, clip.sourceEnd)
                guard sourceEnd > sourceStart,
                      let start = TimelineMapper.playbackTime(forSourceTime: sourceStart, clipID: clip.id, in: clips),
                      let end = TimelineMapper.playbackTime(forSourceTime: sourceEnd, clipID: clip.id, in: clips),
                      end > start else { continue }
                var mapped = mask
                mapped.id = UUID()
                mapped.start = start
                mapped.end = end
                output.append(mapped)
            }
        }
        return output.sorted { $0.start < $1.start }
    }

    func scanSensitiveData() {
        guard let mediaURL else { return }
        isScanningSensitive = true
        statusMessage = "Scanning for sensitive data…"
        let phrases = sensitiveCustomPhrases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let scanDuration = max(duration, sourceDuration)
        Task {
            do {
                let detections = try await IntelligenceEngine.scanSensitiveData(url: mediaURL, duration: scanDuration, customPhrases: phrases, includeFaces: true)
                await MainActor.run {
                    let generatedMasks = playbackMasks(from: IntelligenceEngine.masks(from: detections, duration: max(duration, scanDuration)))
                    masks.append(contentsOf: generatedMasks)
                    masks.sort { $0.start < $1.start }
                    isScanningSensitive = false
                    statusMessage = generatedMasks.isEmpty ? "No sensitive data detected." : "Added \(generatedMasks.count) privacy masks."
                    refreshComposition()
                }
            } catch {
                await MainActor.run {
                    isScanningSensitive = false
                    lastError = error.localizedDescription
                }
            }
        }
    }

    func searchScreenText() {
        guard let mediaURL else { return }
        let query = screenSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            statusMessage = "Enter text to search in the video."
            return
        }
        isSearchingScreenText = true
        statusMessage = "Searching screen text…"
        let searchDuration = max(sourceDuration, duration)
        Task {
            do {
                let matches = try await IntelligenceEngine.searchScreenText(url: mediaURL, duration: searchDuration, query: query)
                await MainActor.run {
                    screenTextMatches = matches
                    isSearchingScreenText = false
                    statusMessage = matches.isEmpty ? "No matching screen text found." : "Found \(matches.count) matching text moments."
                }
            } catch {
                await MainActor.run {
                    isSearchingScreenText = false
                    lastError = error.localizedDescription
                }
            }
        }
    }

    func seekToScreenTextMatch(_ match: ScreenTextMatch) {
        let playbackTime = TimelineMapper.playbackTime(forSourceTime: match.time, in: clips) ?? match.time
        seek(min(max(0, playbackTime), max(duration, 0)))
    }

    func readTextAtPlayhead() {
        guard let mediaURL else { return }
        statusMessage = "Reading screen text…"
        let time = TimelineMapper.sourceTime(at: currentTime, in: clips)?.sourceTime ?? currentTime
        Task {
            do {
                let matches = try await IntelligenceEngine.readScreenText(url: mediaURL, at: time)
                await MainActor.run {
                    screenTextMatches = matches
                    statusMessage = matches.isEmpty ? "No screen text found." : "Read \(matches.count) text lines."
                }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    private func playbackCaptions(from words: [TranscriptWord]) -> [CaptionSegment] {
        CaptionEngine.playbackCaptions(from: words, clips: clips)
    }

    func transcribe() {
        guard let mediaURL else { return }
        isTranscribing = true
        statusMessage = "Transcribing speech…"
        Task {
            do {
                let words = try await TranscriptionEngine.transcribe(url: mediaURL)
                await MainActor.run {
                    transcript = words
                    captions = playbackCaptions(from: words)
                    settings.captionsEnabled = !captions.isEmpty
                    isTranscribing = false
                    statusMessage = words.isEmpty ? "No speech was detected." : "Transcript and captions generated."
                    refreshComposition()
                }
            } catch {
                await MainActor.run {
                    isTranscribing = false
                    lastError = error.localizedDescription
                }
            }
        }
    }

    func saveCurrentSettingsAsPreset() {
        let alert = NSAlert()
        alert.messageText = "Save custom preset"
        alert.informativeText = "Stores the current canvas, recording and export settings locally for reuse in the app and MCP preset tools."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Preset name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            var presets = try PresetStore.load()
            presets[name] = settings
            try PresetStore.save(presets)
            customPresetNames = presets.keys.sorted()
            statusMessage = "Preset saved: \(name)."
        } catch {
            lastError = error.localizedDescription
        }
    }

    func applyCustomPreset(_ name: String) {
        do {
            guard let preset = try PresetStore.load()[name] else {
                statusMessage = "Preset not found."
                return
            }
            checkpoint()
            settings = preset
            statusMessage = "Custom preset applied: \(name)."
            refreshComposition()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeCustomPreset(_ name: String) {
        do {
            var presets = try PresetStore.load()
            presets[name] = nil
            try PresetStore.save(presets)
            customPresetNames = presets.keys.sorted()
            statusMessage = "Preset removed: \(name)."
        } catch {
            lastError = error.localizedDescription
        }
    }

    func applyVisualPreset(_ preset: String) {
        checkpoint()
        let oldClips = clips
        settings.applyVisualPresetLook(preset)
        if settings.clipTransitionStyle.lowercased() == "crossfade" || settings.clipTransitionStyle.lowercased() == "overlap" {
            _ = synchronizeCrossfadeOverlaps()
        } else {
            for index in clips.indices { clips[index].overlapAfter = 0 }
        }
        remapPlaybackTimedElementsForClipTimingChange(from: oldClips)
        statusMessage = "Visual preset applied."
        refreshComposition()
    }

    func applyExportPreset(_ preset: String) {
        settings.exportPreset = preset
        switch preset {
        case "studio-720p":
            settings.exportWidth = 0
            settings.exportHeight = 0
            settings.exportAspectRatio = "16:9"
            settings.exportResolution = "720p"
            settings.exportFrameRate = 60
            exportFormat = .mp4
        case "studio-4k":
            settings.exportWidth = 0
            settings.exportHeight = 0
            settings.exportAspectRatio = "16:9"
            settings.exportResolution = "4k"
            settings.exportFrameRate = 60
            exportFormat = .hevc
        case "social-square":
            settings.exportWidth = 0
            settings.exportHeight = 0
            settings.exportAspectRatio = "1:1"
            settings.exportResolution = "1080p"
            settings.exportFrameRate = 30
            exportFormat = .mp4
        case "social-vertical":
            settings.exportWidth = 0
            settings.exportHeight = 0
            settings.exportAspectRatio = "9:16"
            settings.exportResolution = "1080p"
            settings.exportFrameRate = 30
            exportFormat = .mp4
        case "gif-social":
            settings.exportWidth = 960
            settings.exportHeight = 0
            settings.exportAspectRatio = "source"
            settings.exportResolution = "source"
            settings.exportFrameRate = 30
            exportFormat = .gif
        default:
            settings.exportWidth = 0
            settings.exportHeight = 0
            settings.exportAspectRatio = "16:9"
            settings.exportResolution = "1080p"
            settings.exportFrameRate = 60
            exportFormat = .mp4
        }
        refreshComposition()
    }

    func exportProjectArchive() {
        guard let projectURL else {
            statusMessage = "Save the project before creating an archive."
            return
        }
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: "zip") {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = projectURL.deletingPathExtension().lastPathComponent + ".zip"
        guard panel.runModal() == .OK, var output = panel.url else { return }
        if output.pathExtension.isEmpty { output.appendPathExtension("zip") }
        let packageURL = projectURL
        Task.detached {
            do {
                try? FileManager.default.removeItem(at: output)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", packageURL.path, output.path]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw StudioError.exportFailed("Could not create the project archive.")
                }
                await MainActor.run {
                    self.statusMessage = "Project archive exported."
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                }
            } catch {
                await MainActor.run { self.lastError = error.localizedDescription }
            }
        }
    }

    func setShareServerURL(_ value: String) {
        shareServerURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(shareServerURL, forKey: "shareServerURL")
    }

    func configureShareServerToken() {
        let alert = NSAlert()
        alert.messageText = "Share server token"
        alert.informativeText = "The token is stored in the macOS keychain and used only for the configured self-hosted share server."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            KeychainStore.setSecret(field.stringValue, account: "shareServerToken")
            shareServerTokenConfigured = KeychainStore.secret(account: "shareServerToken")?.isEmpty == false
            statusMessage = "Share server token saved."
        } else if response == .alertSecondButtonReturn {
            KeychainStore.deleteSecret(account: "shareServerToken")
            shareServerTokenConfigured = false
            statusMessage = "Share server token cleared."
        }
    }

    func syncCustomPresets(direction: String) {
        Task {
            do {
                if direction == "push" {
                    guard let count = try await RemoteShareClient.uploadPresets() else {
                        await MainActor.run { statusMessage = "Configure a share server URL first." }
                        return
                    }
                    await MainActor.run { statusMessage = "Pushed \(count) presets." }
                } else {
                    guard let count = try await RemoteShareClient.downloadPresets() else {
                        await MainActor.run { statusMessage = "Configure a share server URL first." }
                        return
                    }
                    await MainActor.run {
                        customPresetNames = ((try? PresetStore.load()) ?? [:]).keys.sorted()
                        statusMessage = "Pulled \(count) presets."
                    }
                }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    func refreshShareDestinations() {
        shareDestinations = (try? ShareDestinationStore.load()) ?? []
        sharePluginURLs = ShareDestinationStore.executablePlugins()
    }

    func configureWebhookDestination() {
        let alert = NSAlert()
        alert.messageText = "Add webhook share destination"
        alert.informativeText = "The endpoint receives the exported file as multipart form data. Authentication tokens are stored in the keychain, never in project files."
        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        nameField.placeholderString = "Destination name"
        let urlField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        urlField.placeholderString = "https://example.com/upload"
        let pathField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        pathField.placeholderString = "Response URL JSON path (default: url)"
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 300, height: 86))
        stack.orientation = .vertical
        stack.spacing = 6
        stack.addArrangedSubview(nameField)
        stack.addArrangedSubview(urlField)
        stack.addArrangedSubview(pathField)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !endpoint.isEmpty else {
            lastError = "Destination name and URL are required."
            return
        }
        var destination = ShareDestination(name: name, url: endpoint)
        if !pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            destination.responseURLPath = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        do {
            _ = try ShareDestinationStore.upsert(destination)
            refreshShareDestinations()
            statusMessage = "Share destination saved: \(name)."
            configureShareDestinationToken(destination, optional: true)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func configureShareDestinationToken(_ destination: ShareDestination, optional: Bool = false) {
        let alert = NSAlert()
        alert.messageText = "Bearer token for \(destination.name)"
        alert.informativeText = "Leave blank to skip. The token is stored in the macOS keychain and never written to a project or destination JSON file."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: optional ? "Skip" : "Clear")
        if !optional { alert.addButton(withTitle: "Cancel") }
        let response = alert.runModal()
        if response == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            KeychainStore.setSecret(field.stringValue, account: destination.keychainAccount)
            statusMessage = "Destination token saved."
        } else if !optional, response == .alertSecondButtonReturn {
            KeychainStore.deleteSecret(account: destination.keychainAccount)
            statusMessage = "Destination token cleared."
        }
    }

    func removeShareDestination(_ destination: ShareDestination) {
        do {
            try ShareDestinationStore.remove(id: destination.id)
            refreshShareDestinations()
            statusMessage = "Share destination removed."
        } catch {
            lastError = error.localizedDescription
        }
    }

    func uploadToShareDestination(_ destination: ShareDestination) {
        guard let lastExportedURL else { return }
        Task {
            do {
                let result = try await DirectShareClient.upload(file: lastExportedURL, destination: destination)
                await MainActor.run { presentDirectShareResult(result) }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    func uploadUsingSharePlugin(_ plugin: URL) {
        guard let lastExportedURL else { return }
        Task {
            do {
                let result = try DirectShareClient.runPlugin(plugin, file: lastExportedURL)
                await MainActor.run { presentDirectShareResult(result) }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    private func presentDirectShareResult(_ result: DirectShareResult) {
        localShareLink = result.url
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result.url ?? result.message, forType: .string)
        statusMessage = result.url == nil ? "\(result.destination): \(result.message)" : "\(result.destination) link copied."
    }

    func copyLocalShareLink() {
        guard let lastExportedURL else { return }
        Task {
            do {
                if let remote = try await RemoteShareClient.share(file: lastExportedURL) {
                    await MainActor.run {
                        localShareLink = remote.absoluteString
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(remote.absoluteString, forType: .string)
                        statusMessage = "Self-hosted share link copied."
                    }
                    return
                }
                let url = try LocalShareServer.shared.share(url: lastExportedURL)
                await MainActor.run {
                    localShareLink = url.absoluteString
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    statusMessage = "Local network share link copied. Keep the app open while sharing."
                }
            } catch {
                await MainActor.run { lastError = error.localizedDescription }
            }
        }
    }

    func copyExportedFileToClipboard() {
        guard let lastExportedURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([lastExportedURL as NSURL])
        statusMessage = "Copied exported file."
    }

    func exportBatch() {
        guard canEdit else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder for batch MP4 and HEVC exports"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        }
        isExporting = true
        exportProgress = 0
        localShareLink = nil
        let exportStarted = Date()
        let document = currentDocument()
        let baseName = projectURL?.deletingPathExtension().lastPathComponent ?? mediaURL?.deletingPathExtension().lastPathComponent ?? "openstudio"
        exportTask = Task {
            do {
                let outputs = try await ExportEngine.exportBatch(
                    document: document,
                    outputDirectory: directory,
                    baseName: baseName,
                    formats: [.mp4, .hevc]
                ) { [weak self] progress in
                    Task { @MainActor in self?.exportProgress = progress }
                }
                await MainActor.run {
                    exportTask = nil
                    isExporting = false
                    lastExportedURL = outputs.first
                    let elapsed = max(0.01, Date().timeIntervalSince(exportStarted))
                    statusMessage = String(format: "Batch exported %d files in %.1fs", outputs.count, elapsed)
                    if let first = outputs.first {
                        NSWorkspace.shared.activateFileViewerSelecting([first])
                    }
                }
            } catch {
                await MainActor.run {
                    exportTask = nil
                    isExporting = false
                    if error is CancellationError {
                        statusMessage = "Batch export canceled."
                    } else {
                        lastError = error.localizedDescription
                    }
                }
            }
        }
    }

    func cancelExport() {
        guard isExporting else { return }
        exportTask?.cancel()
        statusMessage = "Canceling export…"
    }

    func export() {
        guard canEdit else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = []
        let base = projectURL?.deletingPathExtension().lastPathComponent ?? mediaURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        panel.nameFieldStringValue = base + "-edited." + exportFormat.fileExtension
        // Default beside the project package, never inside it. NSSavePanel
        // otherwise reuses the last-visited directory, which can be the
        // package interior because `.openstudio` bundles open as folders.
        panel.directoryURL = projectURL?.deletingLastPathComponent() ?? mediaURL?.deletingLastPathComponent() ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, var output = panel.url else { return }
        if output.pathExtension.isEmpty {
            output.appendPathExtension(exportFormat.fileExtension)
        }
        if isPlaying {
            player.pause()
            isPlaying = false
        }
        isExporting = true
        exportProgress = 0
        localShareLink = nil
        let exportStarted = Date()
        let document = currentDocument()
        let format = exportFormat
        exportTask = Task {
            do {
                try await ExportEngine.export(document: document, output: output, format: format) { [weak self] progress in
                    Task { @MainActor in self?.exportProgress = progress }
                }
                await MainActor.run {
                    exportTask = nil
                    isExporting = false
                    lastExportedURL = output
                    showQuickExport = false
                    let elapsed = max(0.01, Date().timeIntervalSince(exportStarted))
                    let speed = duration > 0 ? duration / elapsed : 0
                    statusMessage = String(format: "Exported %@ in %.1fs (%.1fx realtime)", output.lastPathComponent, elapsed, speed)
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                }
            } catch {
                await MainActor.run {
                    exportTask = nil
                    isExporting = false
                    if error is CancellationError {
                        try? FileManager.default.removeItem(at: output)
                        statusMessage = "Export canceled."
                    } else {
                        lastError = error.localizedDescription
                    }
                }
            }
        }
    }
}
