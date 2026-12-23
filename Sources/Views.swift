import SwiftUI
import AppKit
import AVKit
import AVFoundation

private let panel = StudioTheme.panel
private let panel2 = StudioTheme.panel2
private let panel3 = StudioTheme.panel3
private let stroke = StudioTheme.stroke
private let accent = StudioTheme.accent
private let violet = StudioTheme.secondaryAccent
private let orange = StudioTheme.tertiaryAccent
private let red = StudioTheme.danger
private let maskAccent = Color(white: 0.34)
private let timelineTrackHeight: CGFloat = 132
private let timelineTotalHeight: CGFloat = 162

/// SwiftUI's `translation` is normally the total drag distance, but macOS can
/// coalesce the final mouse-moving batches on remote/virtualized desktops. The
/// ended value still carries the pointer location, so use whichever absolute
/// horizontal measurement is larger. Both values share the same drag origin;
/// choosing the larger magnitude preserves normal exact tracking while making
/// fast physical drags immune to a dropped final translation update.
private func effectiveDragTranslationX(_ value: DragGesture.Value) -> CGFloat {
    let locationDelta = value.location.x - value.startLocation.x
    return abs(locationDelta) > abs(value.translation.width) ? locationDelta : value.translation.width
}

struct StudioRootView: View {
    @EnvironmentObject private var state: StudioState
    @State private var didOpenLaunchProject = false

    var body: some View {
        GeometryReader { geometry in
            let compactNavigation = geometry.size.width < 1120
            let compactInspector = geometry.size.width < 1240
            ZStack {
                StudioTheme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    TopBar(compact: geometry.size.width < 1120)
                    HStack(spacing: 0) {
                        if !state.previewFocusMode {
                            LeftRail(compact: compactNavigation)
                            Divider().overlay(stroke)
                        }
                        VStack(spacing: 0) {
                            PreviewCanvas()
                                // The AVPlayer surface itself is passive, but the preview
                                // container must remain hit-testable: clicking the canvas is
                                // also the standard macOS way to resign an inspector text field.
                                .allowsHitTesting(true)
                            PlaybackControls()
                                .padding(.horizontal, 30)
                                .padding(.vertical, 4)
                                // Keep the transport in ordinary layout rather than floating over
                                // the layer-backed player. Physical probing on Apple Silicon showed
                                // that an overlay could render and expose correct Accessibility
                                // geometry while still losing mouse hit routing; a dedicated strip
                                // preserves the same compact capsule without depending on overlay
                                // hit ordering. Keep the strip visible (dimmed until media is
                                // editable) rather than hiding it at launch: visibility and hit
                                // registration then never need to be rediscovered dynamically.
                                .opacity(state.canEdit ? 1 : 0.38)
                            TimelineView()
                        }
                        if !state.previewFocusMode {
                            Divider().overlay(stroke)
                            InspectorView(compact: compactInspector)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if state.showQuickExport && state.canEdit {
                    QuickExportBanner()
                        .padding(.bottom, 18)
                }
            }
            // Focus mode deliberately swaps panels without a large animated
            // transition: the instantaneous layout is faster and avoids Metal
            // transition rendering on virtualized/headless GPUs.
            .tint(accent)
            .onAppear {
                StudioAppDelegate.registerOpenProjectHandler { url in
                    Task { @MainActor in state.openProject(at: url) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    // Do not launch with inspector text focus: a first-responder
                    // text field silently disables editor hotkeys until the user
                    // clicks elsewhere. Explicit field clicks still focus normally.
                    NSApplication.shared.windows.first(where: { $0.isVisible })?.makeFirstResponder(nil)
                }
                let arguments = CommandLine.arguments
                if !didOpenLaunchProject {
                    didOpenLaunchProject = true
                    if let flagIndex = arguments.firstIndex(of: "--open"),
                       arguments.indices.contains(flagIndex + 1) {
                        let path = (arguments[flagIndex + 1] as NSString).expandingTildeInPath
                        state.openProject(at: URL(fileURLWithPath: path))
                    }
                }
                if let index = arguments.firstIndex(of: "--ui-probe-report"), arguments.indices.contains(index + 1) {
                    state.installUIProbeReporting(path: (arguments[index + 1] as NSString).expandingTildeInPath)
                }
                if let index = arguments.firstIndex(of: "--ui-size"), arguments.indices.contains(index + 1) {
                    let parts = arguments[index + 1].split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            guard let window = NSApplication.shared.windows.first(where: { $0.isVisible }) else { return }
                            window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                            window.center()
                        }
                    }
                }
            }
            .alert("OpenStudio Native", isPresented: Binding(
                get: { state.lastError != nil },
                set: { if !$0 { state.lastError = nil } }
            )) {
                Button("OK") { state.lastError = nil }
            } message: {
                Text(state.lastError ?? "")
            }
        }
    }
}


struct QuickExportBanner: View {
    @EnvironmentObject private var state: StudioState

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(accent)
                Image(systemName: "checkmark").font(.system(size: 13, weight: .black)).foregroundStyle(.black)
            }.frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Recording ready").font(.system(size: 13, weight: .bold))
                Text("Trim, polish, or export it now.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button("Export now", action: state.export).buttonStyle(StudioButtonStyle(prominent: true, compact: true))
            Button("Save project", action: state.saveProject).buttonStyle(StudioButtonStyle(compact: true))
            Button {
                state.showQuickExport = false
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color.white.opacity(0.07)))
            .accessibilityLabel(Text("Dismiss recording ready banner"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(panel2))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(stroke, lineWidth: 1))
    }
}

struct TopBar: View {
    @EnvironmentObject private var state: StudioState
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            BrandBlock(compact: compact)
            Spacer()
            if state.isTranscribing {
                ProgressView().controlSize(.small)
                Text("Transcribing").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            if state.isExporting {
                ProgressView(value: state.exportProgress).frame(width: 120)
                Text("\(Int(state.exportProgress * 100))%")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button("Cancel", action: state.cancelExport)
                    .buttonStyle(StudioButtonStyle(compact: true))
            }
            if !state.isExporting && !(state.isRecording && compact) {
                Picker("Format", selection: $state.exportFormat) {
                    ForEach(StudioExportFormat.allCases, id: \.self) { format in
                        Text(format.rawValue.uppercased()).tag(format)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: compact ? 118 : 136)
                .accessibilityIdentifier("top.format")
            }
            if !(state.isRecording && compact) {
                Button(action: state.importMedia) { Label("Import", systemImage: "square.and.arrow.down") }
                    .buttonStyle(StudioButtonStyle())
                    .accessibilityIdentifier("top.import")
            }
            Button(action: state.togglePreviewFocusMode) {
                Image(systemName: state.previewFocusMode ? "eye.fill" : "eye")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 20)
            }
            .buttonStyle(StudioButtonStyle(compact: true))
            .help(state.previewFocusMode ? "Show editing panels" : "Focus preview")
            .accessibilityLabel(Text(state.previewFocusMode ? "Show editing panels" : "Focus preview"))
            .accessibilityIdentifier("preview.focus")
            if state.isRecording {
                Button(action: state.toggleRecordingPause) {
                    Label(state.isRecordingPaused ? "Resume" : "Pause", systemImage: state.isRecordingPaused ? "play.circle" : "pause.circle")
                }
                .buttonStyle(StudioButtonStyle(compact: true))
                .accessibilityIdentifier("top.recording-pause")
                Button(action: state.addRecordingMarker) {
                    Label("Marker", systemImage: "bookmark")
                }
                .buttonStyle(StudioButtonStyle(compact: true))
                .accessibilityIdentifier("top.recording-marker")
                Menu("More") {
                    Button("Restart", action: state.restartRecording)
                    Button("Cancel", role: .destructive, action: state.cancelRecording)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 62)
            }
            Button(action: state.toggleRecording) {
                Label(state.isRecording ? "Stop" : "Record", systemImage: state.isRecording ? "stop.circle.fill" : "record.circle")
            }
            .buttonStyle(StudioButtonStyle(prominent: true, danger: state.isRecording))
            .accessibilityIdentifier("top.record")
            if !(state.isRecording && compact) {
                Button(action: state.export) { Label("Export", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(StudioButtonStyle(prominent: true))
                    .accessibilityIdentifier("top.export")
                    .disabled(!state.canEdit || state.isExporting)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .background(panel.opacity(0.92))
        .overlay(alignment: .bottom) { Rectangle().fill(stroke).frame(height: 1) }
    }
}

struct BrandBlock: View {
    @EnvironmentObject private var state: StudioState
    var compact = false
    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(accent)
                .frame(width: 28, height: 28)
                .overlay(Image(systemName: "film.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.black))
            VStack(alignment: .leading, spacing: 1) {
                Text("OpenStudio Native").font(.system(size: 13, weight: .bold))
                if !compact {
                    Text(state.statusMessage).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

struct LeftRail: View {
    @EnvironmentObject private var state: StudioState
    var compact = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if !compact { RailSection(title: "CREATE") }
                RailButton(icon: "record.circle", title: "Screen", subtitle: "Capture display", active: state.isRecording, compact: compact, action: state.toggleRecording)
                RailButton(icon: "video", title: "Import", subtitle: "Open video", active: false, compact: compact, action: state.importMedia)
                RailButton(icon: "plus.rectangle.on.rectangle", title: "Add clip", subtitle: "Append media", active: false, compact: compact, action: state.appendMedia).disabled(!state.canEdit)
                RailButton(icon: "tray.and.arrow.down", title: "Save", subtitle: "OpenStudio package", active: false, compact: compact, action: state.saveProject).disabled(!state.canEdit)
                RailButton(icon: "folder", title: "Open", subtitle: "Project package", active: false, compact: compact, action: state.openProject)

                if !compact { RailSection(title: "EDIT") }
                RailButton(icon: "scissors", title: "Split", subtitle: "At playhead", active: false, compact: compact, action: state.splitClipAtPlayhead).disabled(!state.canEdit)
                RailButton(icon: "bandage", title: "Heal", subtitle: "Merge cut", active: false, compact: compact, action: state.mergeSelectedWithNext).disabled(!state.canEdit)
                RailButton(icon: "plus.magnifyingglass", title: "Zoom", subtitle: "Add emphasis", active: false, compact: compact, action: state.addZoom).disabled(!state.canEdit)
                RailButton(icon: "wand.and.stars", title: "Auto zoom", subtitle: "From clicks", active: false, compact: compact, action: state.generateAutoZooms).disabled(!state.canEdit)

                if !compact { RailSection(title: "LAYERS") }
                RailButton(icon: "person.crop.rectangle", title: "Camera", subtitle: "Add layout", active: false, compact: compact, action: state.addCameraLayout).disabled(!state.canEdit)
                RailButton(icon: "eye.slash", title: "Mask", subtitle: "Hide content", active: false, compact: compact, action: state.addMask).disabled(!state.canEdit)
                RailButton(icon: "cursorarrow", title: "Cursor", subtitle: "Style/hide range", active: false, compact: compact, action: { state.addCursorSegment() }).disabled(!state.canEdit)
                RailButton(icon: "text.bubble", title: "Caption", subtitle: "Add text", active: false, compact: compact, action: state.addCaption).disabled(!state.canEdit)
                RailButton(icon: "keyboard", title: "Keys", subtitle: "Shortcut overlay", active: false, compact: compact, action: state.addShortcutOverlay).disabled(!state.canEdit)
                RailButton(icon: "textformat", title: "Title", subtitle: "Intro/outro card", active: false, compact: compact, action: { state.addTitleCard(template: .lowerThird) }).disabled(!state.canEdit)
                RailButton(icon: "text.bubble.fill", title: "Callout", subtitle: "Text annotation", active: false, compact: compact, action: { state.addAnnotation(kind: .text) }).disabled(!state.canEdit)
                RailButton(icon: "arrow.up.right", title: "Arrow", subtitle: "Point at UI", active: false, compact: compact, action: { state.addAnnotation(kind: .arrow) }).disabled(!state.canEdit)
                RailButton(icon: "light.max", title: "Spotlight", subtitle: "Focus region", active: false, compact: compact, action: { state.addAnnotation(kind: .spotlight) }).disabled(!state.canEdit)
                RailButton(icon: "waveform.badge.mic", title: "Transcribe", subtitle: "Speech captions", active: state.isTranscribing, compact: compact, action: state.transcribe).disabled(!state.canEdit || state.isTranscribing)

            }
            .frame(width: compact ? 50 : 170, alignment: .leading)
            .padding(14)
        }
        .frame(width: compact ? 78 : 198)
        .background(panel.opacity(0.72))
    }
}

struct RailSection: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundStyle(.secondary)
            .tracking(1.2)
            .padding(.top, 4)
    }
}

struct RailButton: View {
    let icon: String
    let title: String
    let subtitle: String
    let active: Bool
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 0 : 10) {
                if compact { Spacer(minLength: 0) }
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(active ? .black : .white)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(active ? accent : StudioTheme.accentSoft))
                if compact {
                    Spacer(minLength: 0)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(active ? Color.black : Color.white)
                        Text(subtitle).font(.system(size: 9.5)).foregroundStyle(active ? Color.black.opacity(0.58) : StudioTheme.textSecondary)
                    }
                    Spacer()
                }
            }
            .padding(compact ? 6 : 8)
            .background(RoundedRectangle(cornerRadius: StudioTheme.controlRadius, style: .continuous).fill(active ? accent : Color.white.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: StudioTheme.controlRadius, style: .continuous).stroke(active ? accent : stroke))
        }
        .buttonStyle(.plain)
        .help("\(title) — \(subtitle)")
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("rail." + title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
}

/// Lightweight player-layer host. AVPlayerView — even with its visible chrome
/// disabled — can remain the AppKit hit-test owner above the SwiftUI transport
/// overlay and swallow real mouse clicks. A plain layer host displays the same
/// video without competing for events.
struct PreviewFocusClickSurface: NSViewRepresentable {
    let isActive: Bool

    func makeNSView(context: Context) -> PreviewFocusClickView {
        PreviewFocusClickView()
    }

    func updateNSView(_ nsView: PreviewFocusClickView, context: Context) {
        nsView.isActive = isActive
    }
}

final class PreviewFocusClickView: NSView {
    var isActive = true

    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isActive ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // A text edit can make AppKit route key status through the temporary
        // field-editor machinery on macOS 15. Without explicit click-through,
        // the first physical click back into the editor is consumed only for
        // activation and never reaches the SwiftUI canvas gesture.
        true
    }

    override func mouseDown(with event: NSEvent) {
        for window in NSApplication.shared.windows where window.isVisible {
            window.endEditing(for: nil)
            window.makeFirstResponder(nil)
        }
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerContainer {
        PlayerLayerContainer(player: player)
    }

    func updateNSView(_ nsView: PlayerLayerContainer, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

final class PlayerLayerContainer: NSView {
    let playerLayer: AVPlayerLayer

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The video surface is passive editor content; SwiftUI controls layered
        // above it must receive every mouse-down directly, including the first.
        nil
    }
}

struct PreviewCanvas: View {
    @EnvironmentObject private var state: StudioState

    var body: some View {
        ZStack {
            StudioTheme.background
            if state.canEdit {
                PlayerView(player: state.player)
                    // Video is passive editor content. Besides the AppKit host
                    // returning nil from hitTest, keep SwiftUI itself from
                    // treating the player surface as an event owner above the
                    // transport overlay.
                    .allowsHitTesting(false)
                    .overlay {
                        if let freezeFrame = state.compositionFreezeFrame {
                            ZStack {
                                Color.black
                                Image(nsImage: freezeFrame)
                                    .resizable()
                                    .scaledToFit()
                            }
                            // The freeze frame is passive visual coverage while a
                            // composition rebuilds; it must never intercept the
                            // transport controls layered above the player.
                            .allowsHitTesting(false)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: StudioTheme.previewRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: StudioTheme.previewRadius, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))
                    .padding(34)
            } else {
                EmptyPreview(action: state.importMedia)
            }
            // Keep this transparent click surface above the passive layer-backed
            // player. It is deliberately inactive in the empty state so the
            // import control beneath it remains directly clickable.
            PreviewFocusClickSurface(isActive: state.canEdit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The player layer is intentionally passive, so the canvas includes a
        // native click-through surface which explicitly ends field-editor text
        // input even when the first click is also reactivating the window.
        .overlay(alignment: .top) {
            if state.isRecording && !state.settings.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(state.settings.speakerNotes)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(18)
                    .frame(maxWidth: 680)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.black.opacity(0.78)))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(stroke))
                    .padding(.top, 26)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if state.isRecording && state.settings.cameraEnabled, let layer = state.makeCameraPreviewLayer() {
                CameraPreviewView(layer: layer)
                    .frame(width: 178, height: 118)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.24), lineWidth: 1))
                    .padding(24)
            }
        }
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> CameraPreviewContainer {
        CameraPreviewContainer(layer: layer)
    }

    func updateNSView(_ nsView: CameraPreviewContainer, context: Context) {
        nsView.previewLayer = layer
    }
}

final class CameraPreviewContainer: NSView {
    var previewLayer: AVCaptureVideoPreviewLayer {
        didSet {
            layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            previewLayer.frame = bounds
            layer?.addSublayer(previewLayer)
        }
    }

    init(layer previewLayer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = previewLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}

struct EmptyPreview: View {
    @EnvironmentObject private var state: StudioState
    let action: () -> Void
    var body: some View {
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(panel2)
                .frame(maxWidth: 500)
                .frame(height: 340)
                .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).stroke(stroke))
                .overlay {
                    VStack(spacing: 13) {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(accent)
                        Text("Beautiful screen recordings, rebuilt openly")
                            .font(.system(size: 20, weight: .bold))
                        Text("Capture a display with camera, microphone, system audio, cursor events, then edit clips, zooms, masks, captions and layouts.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 390)
                        Button("Choose video", action: action)
                            .buttonStyle(StudioButtonStyle(prominent: true))
                        let recents = state.recentProjectPaths.filter { FileManager.default.fileExists(atPath: $0) }.prefix(3)
                        if !recents.isEmpty {
                            VStack(spacing: 6) {
                                Text("Recent projects").font(.system(size: 9.5, weight: .heavy)).foregroundStyle(.secondary).tracking(0.7)
                                ForEach(Array(recents), id: \.self) { path in
                                    Button {
                                        state.openProject(at: URL(fileURLWithPath: path))
                                    } label: {
                                        Label(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, systemImage: "folder")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(StudioButtonStyle(compact: true))
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
        }
    }
}

struct TransportButton: View, Equatable {
    let isPlaying: Bool
    let isEnabled: Bool
    let action: () -> Void

    static func == (lhs: TransportButton, rhs: TransportButton) -> Bool {
        lhs.isPlaying == rhs.isPlaying && lhs.isEnabled == rhs.isEnabled
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(accent))
                .foregroundStyle(.black)
        }
        .buttonStyle(.plain)
        // Keep the view identity stable while the surrounding time labels redraw
        // at playback cadence. Enabled state participates in equality so the
        // first empty-to-editable transition refreshes SwiftUI's mouse hit
        // registration instead of leaving the control with launch-time state.
        .disabled(!isEnabled)
        .accessibilityLabel(Text(isPlaying ? "Pause playback" : "Play"))
        .accessibilityIdentifier("playback.toggle")
    }
}

struct PlaybackControls: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        HStack(spacing: 12) {
            // Keep the transport outside the per-tick time-label redraw path;
            // only the playing glyph needs to update while time text and the
            // slider continue to refresh around it.
            TransportButton(isPlaying: state.isPlaying, isEnabled: state.canEdit, action: state.togglePlayback)
                .equatable()
            Text(formatTime(state.currentTime)).monospacedDigit()
            Slider(value: Binding(get: { state.currentTime }, set: { state.seek($0) }), in: 0...max(state.duration, 0.01))
                .disabled(!state.canEdit)
                .accessibilityLabel(Text("Playback position"))
                .accessibilityIdentifier("playback.position")
            Text(formatTime(state.duration)).monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 570)
        .background(Capsule().fill(.black.opacity(0.6)))
        .overlay(Capsule().stroke(stroke))
    }
}

struct TimelineView: View {
    @EnvironmentObject private var state: StudioState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineHeader()
            GeometryReader { geometry in
                let endPadding: CGFloat = state.timelineMagnification > 1.01 ? 32 : 0
                let trackWidth = max(geometry.size.width, geometry.size.width * CGFloat(state.timelineMagnification))
                Group {
                    if state.timelineMagnification <= 1.01 {
                        // At 1× the timeline exactly fits. Do not instantiate an
                        // AppKit scroll view at all: even with scrolling disabled,
                        // HostingScrollView/NSClipView can win edge mouse tracking
                        // before SwiftUI's trim gestures on macOS.
                        TimelineTracks(width: trackWidth)
                            .frame(width: trackWidth, height: timelineTrackHeight)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            TimelineTracks(width: trackWidth)
                                .frame(width: trackWidth, height: timelineTrackHeight)
                                // Reserve a small trailing runway while magnified so the
                                // final clip edge and its invisible trim zone are never
                                // flush with the clipped viewport edge.
                                .padding(.trailing, endPadding)
                        }
                    }
                }
                .frame(width: geometry.size.width, height: timelineTrackHeight)
                // Clip the horizontally scrolling track to the viewport. Without
                // this, magnified lane content can paint outside the timeline
                // container when SwiftUI re-layouts the scrollable width.
                .clipped()
            }
            .frame(height: timelineTrackHeight)
        }
        .padding(14)
        // Outer height = padding (28) + header row and spacing (30) + track
        // (timelineTrackHeight). Keeping these dimensions coupled prevents
        // overflow/compression artifacts that previously let lane content
        // paint below the container at high magnification.
        .frame(height: timelineTotalHeight + 28)
        .background(panel.opacity(0.86))
        .overlay(alignment: .top) { Rectangle().fill(stroke).frame(height: 1) }
    }
}

struct TimelineHeader: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        HStack {
            Text("TIMELINE").font(.system(size: 10, weight: .heavy)).foregroundStyle(.secondary).tracking(1.1)
            Spacer()
            Text("\(state.clips.count) clips • \(formatTime(state.currentTime)) / \(formatTime(state.duration))")
                .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
            Button("Undo", action: state.undo).buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canUndo)
            Button("Redo", action: state.redo).buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canRedo)
            Button("Split", action: state.splitClipAtPlayhead).buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            Button("Add zoom", action: state.addZoom).buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            HStack(spacing: 3) {
                Button {
                    state.adjustTimelineMagnification(multiplying: 1 / 1.35)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.045)))
                }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .foregroundStyle(.secondary)
                    .help("Zoom timeline out")
                    .accessibilityLabel(Text("Zoom timeline out"))
                    .accessibilityIdentifier("timeline.zoom-out")
                Text(String(format: "%.1f×", state.timelineMagnification))
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .trailing)
                Slider(value: Binding(
                    get: { state.timelineMagnification },
                    set: { state.timelineMagnification = max(1, min(8, $0)) }
                ), in: 1...8)
                    .frame(width: 48)
                    .controlSize(.mini)
                    .help("Timeline magnification")
                    .accessibilityLabel(Text("Timeline magnification"))
                    .accessibilityIdentifier("timeline.magnification")
                Button {
                    state.adjustTimelineMagnification(multiplying: 1.35)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.045)))
                }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .foregroundStyle(.secondary)
                    .help("Zoom timeline in")
                    .accessibilityLabel(Text("Zoom timeline in"))
                    .accessibilityIdentifier("timeline.zoom-in")
            }
        }
    }
}

struct TimelineTracks: View {
    @EnvironmentObject private var state: StudioState
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(panel2)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(stroke))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard state.duration > 0 else { return }
                    let ratio = max(0, min(1, value.location.x / max(width, 1)))
                    state.seek(Double(ratio) * state.duration)
                })
            if state.duration > 0 {
                clipLane
                overlayLane
                snapGuide
                reorderGuide
                playhead
            }
        }
    }

    private var clipLane: some View {
        ZStack(alignment: .leading) {
            WaveformStrip(samples: state.waveformSamples)
                .frame(width: max(1, width - 12), height: 42)
                .padding(.horizontal, 6)
            ZStack(alignment: .leading) {
                ForEach(TimelineMapper.ranges(for: state.clips), id: \.clip.id) { range in
                    ClipBlock(clip: range.clip, width: laneWidth(for: range.end - range.start), selected: state.selectedClipID == range.clip.id)
                        .offset(x: xPosition(range.start))
                        .zIndex(range.clip.id == state.selectedClipID ? 2 : 1)
                }
            }
            .padding(.horizontal, 6)
        }
        .offset(y: -29)
    }

    private var overlayLane: some View {
        ZStack(alignment: .leading) {
            ForEach(state.zooms) { zoom in
                EditableLanePill(color: orange, x: xPosition(zoom.start), width: laneWidth(for: zoom.end - zoom.start), y: 2, label: "Z", overlayID: zoom.id, start: zoom.start, end: zoom.end, trackWidth: width, inspectorAnchor: "inspector-zoom") { start, end in
                    state.updateOverlayTiming(kind: "zoom", id: zoom.id, start: start, end: end)
                }
            }
            ForEach(state.cameraLayouts) { layout in
                EditableLanePill(color: accent, x: xPosition(layout.start), width: laneWidth(for: layout.end - layout.start), y: 15, label: "C", overlayID: layout.id, start: layout.start, end: layout.end, trackWidth: width, inspectorAnchor: "inspector-camera") { start, end in
                    state.updateOverlayTiming(kind: "camera", id: layout.id, start: start, end: end)
                }
            }
            ForEach(state.masks) { mask in
                EditableLanePill(color: maskAccent, x: xPosition(mask.start), width: laneWidth(for: mask.end - mask.start), y: 28, label: "M", overlayID: mask.id, start: mask.start, end: mask.end, trackWidth: width, inspectorAnchor: "inspector-mask") { start, end in
                    state.updateOverlayTiming(kind: "mask", id: mask.id, start: start, end: end)
                }
            }
            ForEach(state.captions) { caption in
                EditableLanePill(color: violet, x: xPosition(caption.start), width: laneWidth(for: caption.end - caption.start), y: 41, label: "T", overlayID: caption.id, start: caption.start, end: caption.end, trackWidth: width, inspectorAnchor: "inspector-caption") { start, end in
                    state.updateOverlayTiming(kind: "caption", id: caption.id, start: start, end: end)
                }
            }
            ForEach(state.cursorSegments) { segment in
                EditableLanePill(color: .white, x: xPosition(segment.start), width: laneWidth(for: segment.end - segment.start), y: 54, label: "P", overlayID: segment.id, start: segment.start, end: segment.end, trackWidth: width, inspectorAnchor: "inspector-cursor") { start, end in
                    state.updateOverlayTiming(kind: "cursor", id: segment.id, start: start, end: end)
                }
            }
            ForEach(state.interactionEvents.filter { $0.type == .marker }) { marker in
                LanePill(color: accent, x: xPosition(TimelineMapper.playbackTime(forSourceTime: marker.time, in: state.clips) ?? marker.time), width: 12, y: -14, label: "!")
            }
        }
    }

    private var snapGuide: some View {
        Group {
            if let guideTime = state.snappingGuideTime {
                Rectangle()
                    .fill(accent.opacity(0.72))
                    .frame(width: 5, height: 124)
                    .offset(x: xPosition(guideTime) - 2.5, y: 0)
            }
        }
    }

    private var reorderGuide: some View {
        Group {
            if let indicatorTime = state.clipReorderIndicatorTime {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent.opacity(0.9))
                    .frame(width: 4, height: 42)
                    .offset(x: xPosition(indicatorTime) - 2, y: -29)
            }
        }
    }

    private var playhead: some View {
        Rectangle()
            .fill(.white)
            .frame(width: 2, height: 124)
            .offset(x: xPosition(state.currentTime) - 1, y: 0)
    }

    private var laneContentWidth: CGFloat {
        // Clip and overlay lanes have six points of horizontal breathing room.
        // Timing geometry must use the same inner width as that padding, or the
        // final edges drift twelve points out of the visible/clickable lane.
        max(1, width - 12)
    }

    private func laneWidth(for duration: Double) -> CGFloat {
        max(5, laneContentWidth * CGFloat(duration / max(state.duration, 0.01)))
    }

    private func xPosition(_ time: Double) -> CGFloat {
        laneContentWidth * CGFloat(max(0, min(1, time / max(state.duration, 0.01))))
    }
}

struct ClipThumbnailStrip: View {
    let clip: TimelineClip
    @State private var images: [NSImage] = []

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            if images.isEmpty {
                Color.clear
            }
        }
        // Thumbnails describe the clip's visible source range. The loader
        // debounces/cancels stale requests, so including the rounded trim range
        // keeps split and trimmed segments truthful without starting a decode
        // for every intermediate pixel of a drag.
        .task(id: Self.cacheKey(for: clip)) {
            let loaded = await Self.load(clip: clip)
            let unchanged = loaded.count == images.count && zip(loaded, images).allSatisfy { pair in pair.0 === pair.1 }
            if !loaded.isEmpty && !unchanged {
                images = loaded
            }
        }
    }

    private nonisolated static func cacheKey(for clip: TimelineClip) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: clip.mediaPath)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let start = (clip.sourceStart * 10).rounded() / 10
        let end = (clip.sourceEnd * 10).rounded() / 10
        return "\(clip.mediaPath)|\(modified)|\(size)|\(start)-\(end)"
    }

    private nonisolated static func load(clip: TimelineClip) async -> [NSImage] {
        // A nonisolated async helper already runs away from the view actor, so
        // media decoding does not need another detached task or an NSImage hop.
        let key = cacheKey(for: clip) as NSString
        if let cached = ThumbnailCache.shared.object(forKey: key) {
            return cached as? [NSImage] ?? []
        }
        // Coalesce rapid trim revisions before touching AVFoundation. SwiftUI
        // cancels this task as soon as the clip timing key changes again.
        try? await Task.sleep(nanoseconds: 160_000_000)
        if Task.isCancelled { return [] }
        let asset = AVURLAsset(url: URL(fileURLWithPath: clip.mediaPath))
        let duration = (try? await asset.load(.duration).seconds) ?? max(clip.sourceEnd, 0.1)
        let sourceStart = max(0, min(duration, clip.sourceStart))
        let sourceEnd = max(sourceStart + 0.05, min(duration, clip.sourceEnd))
        let sourceDuration = max(0.05, sourceEnd - sourceStart)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 120)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)
        var output: [NSImage] = []
        for fraction in [0.08, 0.5, 0.92] {
            let time = sourceStart + sourceDuration * fraction
            if let cgImage = try? await generator.cgImage(at: CMTime(seconds: time, preferredTimescale: 600)) {
                output.append(NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
            }
        }
        if !output.isEmpty {
            ThumbnailCache.shared.setObject(output as NSArray, forKey: key)
        }
        return output
    }
}

private enum ThumbnailCache {
    static let shared: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.countLimit = 80
        return cache
    }()
}

enum UIProbeTimelineDiagnostics {
    nonisolated(unsafe) static var clipBodyDragCount = 0
    nonisolated(unsafe) static var clipTrimDragCount = 0
    nonisolated(unsafe) static var overlayMoveDragCount = 0
    nonisolated(unsafe) static var overlayEdgeDragCount = 0
    nonisolated(unsafe) static var clipBodyLastTranslationX: Double = 0
    nonisolated(unsafe) static var clipBodyLastLocationDeltaX: Double = 0
    nonisolated(unsafe) static var clipBodyLastWidth: Double = 0
    nonisolated(unsafe) static var clipBodyLastProposedCenter: Double = -1
    nonisolated(unsafe) static var clipBodyLastInsertion: Int = -1
    nonisolated(unsafe) static var overlayMoveTranslations: [Double] = []
    nonisolated(unsafe) static var overlayMoveLocationDeltas: [Double] = []
    nonisolated(unsafe) static var overlayMoveFinalTranslationX: Double = 0
    nonisolated(unsafe) static var overlayMoveFinalLocationDeltaX: Double = 0
    nonisolated(unsafe) static var overlayMoveLastStartLocationX: Double = 0
    nonisolated(unsafe) static var overlayMoveLastWidth: Double = 0
    nonisolated(unsafe) static var overlayMoveLastTrackWidth: Double = 0
}

struct ClipBlock: View {
    @EnvironmentObject private var state: StudioState
    let clip: TimelineClip
    let width: CGFloat
    let selected: Bool
    @State private var leftDragInitial: TimelineClip?
    @State private var rightDragInitial: TimelineClip?
    @State private var dragWidth: CGFloat = 1
    @State private var reorderBegan = false
    @State private var reorderOffset: CGFloat = 0
    @State private var hoverFraction: CGFloat = 0.5
    @State private var bodyCursorPushed = false
    @State private var trimCursorPushed = false
    @State private var activeDragMode: ClipDragMode?

    private enum ClipDragMode {
        case body
        case leftTrim
        case rightTrim
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(panel3)
            .frame(width: width, height: 42)
            .overlay {
                ClipThumbnailStrip(clip: clip)
                    // The thumbnail images are decorative hit-test-transparent
                    // content. Pinning them to the exact clip frame keeps their
                    // decoded NSImage intrinsic size from expanding the 42pt
                    // lane and stealing edge gestures on dense timelines.
                    .frame(width: width, height: 42)
                    .opacity(0.78)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .leading) {
                Text(clipLabel)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.85), radius: 3)
                    .lineLimit(1)
                    .padding(.leading, 10)
                    .allowsHitTesting(false)
            }
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(selected ? accent.opacity(0.95) : Color.white.opacity(0.16), lineWidth: selected ? 1.5 : 0.7))
            .overlay(alignment: .leading) { trimHandle(isLeft: true) }
            .overlay(alignment: .trailing) { trimHandle(isLeft: false) }
            .offset(x: reorderOffset)
            .opacity(reorderBegan ? 0.84 : 1)

            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    hoverFraction = max(0, min(1, location.x / max(width, 1)))
                    let nearTrimEdge = location.x <= 24 || location.x >= max(24, width - 24)
                    if nearTrimEdge {
                        if bodyCursorPushed {
                            NSCursor.pop()
                            bodyCursorPushed = false
                        }
                        if !trimCursorPushed {
                            NSCursor.resizeLeftRight.push()
                            trimCursorPushed = true
                        }
                    } else {
                        if trimCursorPushed {
                            NSCursor.pop()
                            trimCursorPushed = false
                        }
                        if !bodyCursorPushed {
                            NSCursor.openHand.push()
                            bodyCursorPushed = true
                        }
                    }
                case .ended:
                    if bodyCursorPushed {
                        NSCursor.pop()
                        bodyCursorPushed = false
                    }
                    if trimCursorPushed {
                        NSCursor.pop()
                        trimCursorPushed = false
                    }
                }
            }
            .contextMenu {
                Button("Select Clip") { state.selectClip(clip.id) }
                Button("Duplicate Clip") { state.duplicateClip(clip.id) }
                Button("Split at Pointer") { state.splitClip(clipID: clip.id, atFraction: hoverFraction) }
                    .disabled(clip.sourceDuration <= 0.12)
                Button("Split at Playhead") {
                    state.selectClip(clip.id)
                    state.splitClipAtPlayhead()
                }
                .disabled(!state.canEdit || !playheadInsideClip)
                Divider()
                Button("Move Left") { state.moveClip(clip.id, by: -1) }
                    .disabled(clipIndex == 0)
                Button("Move Right") { state.moveClip(clip.id, by: 1) }
                    .disabled(clipIndex >= state.clips.count - 1)
                Button("Heal with Next") { state.mergeClipWithNext(clip.id) }
                    .disabled(clipIndex >= state.clips.count - 1)
                Divider()
                Menu("Transition After Clip") {
                    Button("Use Project Transition") {
                        state.selectClip(clip.id)
                        state.resetClipBoundaryTransition(clipID: clip.id)
                    }
                    .disabled(clip.transitionAfter == nil && clip.transitionDurationAfter == nil)
                    Divider()
                    transitionMenuButton("Cut", style: "cut")
                    transitionMenuButton("Dip to Black", style: "fade")
                    transitionMenuButton("Flash", style: "flash")
                    transitionMenuButton("Blur", style: "blur")
                    transitionMenuButton("Crossfade Overlap", style: "crossfade")
                }
                .disabled(clipIndex >= state.clips.count - 1)
                Divider()
                Button("Delete Clip", role: .destructive) { state.deleteClip(clip.id) }
                    .disabled(state.clips.count <= 1)
            }
            // One zero-distance recognizer owns the whole clip and chooses its
            // mode from the initial press location. Separate overlapping child
            // recognizers are unreliable inside a horizontal ScrollView: either
            // the body steals edge drags or the scroll container wins the press.
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
                if activeDragMode == nil {
                    if value.startLocation.x <= 24 {
                        activeDragMode = .leftTrim
                        state.beginClipTimingGesture(clipID: clip.id)
                        leftDragInitial = clip
                        dragWidth = max(1, width)
                    } else if value.startLocation.x >= max(24, width - 24) {
                        activeDragMode = .rightTrim
                        state.beginClipTimingGesture(clipID: clip.id)
                        rightDragInitial = clip
                        dragWidth = max(1, width)
                    } else {
                        activeDragMode = .body
                    }
                }
                switch activeDragMode {
                case .leftTrim:
                    UIProbeTimelineDiagnostics.clipTrimDragCount += 1
                    dragLeftTrim(translationX: value.translation.width)
                case .rightTrim:
                    UIProbeTimelineDiagnostics.clipTrimDragCount += 1
                    dragRightTrim(translationX: value.translation.width)
                case .body:
                    UIProbeTimelineDiagnostics.clipBodyDragCount += 1
                    let distance = hypot(value.translation.width, value.translation.height)
                    guard distance >= 8 else { return }
                    if !reorderBegan {
                        state.beginTimelineEdit()
                        state.selectClip(clip.id)
                        reorderBegan = true
                        NSCursor.closedHand.push()
                    }
                    reorderOffset = value.translation.width
                    updateReorderFeedback(translationX: value.translation.width)
                case nil:
                    break
                }
            }.onEnded { value in
                let mode = activeDragMode
                if mode == .body {
                    let finalTranslationX = effectiveDragTranslationX(value)
                    let finalTranslationY = value.location.y - value.startLocation.y
                    let dragDistance = hypot(finalTranslationX, finalTranslationY)
                    // A fast/coalesced drag can legitimately produce too few
                    // intermediate callbacks to cross the visual threshold, yet
                    // its ended translation still describes the user's drag.
                    // Treat that as reordering instead of misinterpreting it as
                    // a click-to-seek. The undo checkpoint is still before any
                    // mutation because clip order is untouched until here.
                    let shouldReorder = reorderBegan || dragDistance >= 8
                    if shouldReorder {
                        let cursorWasPushed = reorderBegan
                        if !reorderBegan {
                            state.beginTimelineEdit()
                            state.selectClip(clip.id)
                        }
                        updateReorderFeedback(translationX: finalTranslationX)
                        UIProbeTimelineDiagnostics.clipBodyLastTranslationX = Double(value.translation.width)
                        UIProbeTimelineDiagnostics.clipBodyLastLocationDeltaX = Double(value.location.x - value.startLocation.x)
                        UIProbeTimelineDiagnostics.clipBodyLastWidth = Double(width)
                        if let center = proposedReorderCenter(translationX: finalTranslationX) {
                            UIProbeTimelineDiagnostics.clipBodyLastProposedCenter = center
                            let insertion = state.reorderInsertionIndex(for: clip.id, proposedCenter: center)
                            UIProbeTimelineDiagnostics.clipBodyLastInsertion = insertion ?? -1
                            if let insertion {
                                state.moveClip(clip.id, toReorderInsertionIndex: insertion)
                            }
                        }
                        reorderBegan = false
                        reorderOffset = 0
                        if cursorWasPushed {
                            NSCursor.pop()
                        }
                        state.clipReorderIndicatorTime = nil
                    } else {
                        state.selectClip(clip.id)
                        if let range = TimelineMapper.ranges(for: state.clips).first(where: { $0.clip.id == clip.id }) {
                            let fraction = max(0, min(1, value.location.x / max(width, 1)))
                            let length = max(0.01, range.end - range.start)
                            state.seek(range.start + Double(fraction) * length)
                        }
                    }
                } else if mode == .leftTrim || mode == .rightTrim {
                    // Trim callbacks can be coalesced on slower/remote macs.
                    // Reapply the absolute final translation before closing the
                    // undoable gesture; because the drag uses its initial clip
                    // range this is idempotent when all intermediate events did
                    // arrive, but preserves the full distance when they did not.
                    let finalTranslationX = effectiveDragTranslationX(value)
                    if mode == .leftTrim {
                        dragLeftTrim(translationX: finalTranslationX)
                    } else {
                        dragRightTrim(translationX: finalTranslationX)
                    }
                    leftDragInitial = nil
                    rightDragInitial = nil
                    state.endClipTimingGesture(clipID: clip.id)
                    state.clearSnappingGuide()
                }
                activeDragMode = nil
            })
            .onDisappear {
                if reorderBegan {
                    NSCursor.pop()
                    reorderBegan = false
                    reorderOffset = 0
                }
                if bodyCursorPushed {
                    NSCursor.pop()
                    bodyCursorPushed = false
                }
                if trimCursorPushed {
                    NSCursor.pop()
                    trimCursorPushed = false
                }
            }
    }

    private var clipIndex: Int {
        state.clips.firstIndex(where: { $0.id == clip.id }) ?? 0
    }

    private var playheadInsideClip: Bool {
        guard let range = TimelineMapper.ranges(for: state.clips).first(where: { $0.clip.id == clip.id }) else { return false }
        return state.currentTime >= range.start && state.currentTime <= range.end
    }

    private var boundaryStyleAfterClip: String? {
        guard clipIndex + 1 < state.clips.count else { return nil }
        return state.boundaryTransitionStyle(at: clipIndex)
    }

    private func transitionMenuButton(_ title: String, style: String) -> some View {
        Button {
            state.selectClip(clip.id)
            state.setClipBoundaryTransitionStyle(clipID: clip.id, style: style)
        } label: {
            HStack {
                Text(title)
                if boundaryStyleAfterClip == style {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private func proposedReorderCenter(translationX: CGFloat) -> Double? {
        guard let range = TimelineMapper.ranges(for: state.clips).first(where: { $0.clip.id == clip.id }) else { return nil }
        let playbackDuration = max(0.01, range.end - range.start)
        let deltaTime = Double(translationX / max(1, width)) * playbackDuration
        return (range.start + range.end) / 2 + deltaTime
    }

    private func updateReorderFeedback(translationX: CGFloat) {
        guard let center = proposedReorderCenter(translationX: translationX),
              let insertion = state.reorderInsertionIndex(for: clip.id, proposedCenter: center) else { return }
        state.clipReorderIndicatorTime = state.reorderIndicatorTime(for: clip.id, insertion: insertion)
    }

    private func dragLeftTrim(translationX: CGFloat) {
        guard let initial = leftDragInitial else { return }
        let delta = Double(translationX / max(1, dragWidth)) * initial.sourceDuration
        let proposed = min(max(0, initial.sourceStart + delta), initial.sourceEnd - 0.05)
        let clipWidth = Double(max(CGFloat(1), dragWidth))
        let threshold = min(0.22, max(0.035, 8 * initial.sourceDuration / clipWidth))
        let snapped = state.snapClipEdge(clipID: clip.id, proposedSourceTime: proposed, threshold: threshold)
        state.updateClip(clip.id) { editable in
            editable.sourceStart = snapped
        }
    }

    private func dragRightTrim(translationX: CGFloat) {
        guard let initial = rightDragInitial else { return }
        let delta = Double(translationX / max(1, dragWidth)) * initial.sourceDuration
        let proposed = max(initial.sourceStart + 0.05, initial.sourceEnd + delta)
        let clipWidth = Double(max(CGFloat(1), dragWidth))
        let threshold = min(0.22, max(0.035, 8 * initial.sourceDuration / clipWidth))
        let snapped = state.snapClipEdge(clipID: clip.id, proposedSourceTime: proposed, threshold: threshold)
        state.updateClip(clip.id) { editable in
            editable.sourceEnd = snapped
        }
    }

    private func trimHandle(isLeft: Bool) -> some View {
        ZStack(alignment: isLeft ? .leading : .trailing) {
            Color.clear
            RoundedRectangle(cornerRadius: 4)
                .fill(.white.opacity(selected ? 0.42 : 0.16))
                .frame(width: 8, height: 34)
        }
        // Keep the visible strip subtle while giving it a commercially
        // comfortable invisible hit target. Direct body dragging makes this
        // separation essential: near-edge presses must trim rather than move
        // the whole clip.
        .frame(width: 24, height: 40)
        .accessibilityLabel(Text(isLeft ? "Trim clip start" : "Trim clip end"))
        .accessibilityIdentifier(isLeft ? "timeline.clip.trim-left" : "timeline.clip.trim-right")
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active:
                if !trimCursorPushed {
                    NSCursor.resizeLeftRight.push()
                    trimCursorPushed = true
                }
            case .ended:
                if trimCursorPushed {
                    NSCursor.pop()
                    trimCursorPushed = false
                }
            }
        }
    }

    private var clipLabel: String {
        var text = "\(formatTime(clip.sourceStart))–\(formatTime(clip.sourceEnd))"
        if abs(clip.speed - 1) > 0.01 { text += " ×\(String(format: "%.1f", clip.speed))" }
        if clip.muted { text += " muted" }
        return text
    }
}

struct WaveformStrip: View {
    let samples: [Float]

    var body: some View {
        GeometryReader { geometry in
            if samples.isEmpty {
                RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.035))
            } else {
                Path { path in
                    let count = samples.count
                    let center = geometry.size.height / 2
                    for index in 0..<count {
                        let x = geometry.size.width * CGFloat(index) / CGFloat(max(1, count - 1))
                        let amplitude = CGFloat(samples[index]) * center * 0.88
                        path.move(to: CGPoint(x: x, y: center - amplitude))
                        path.addLine(to: CGPoint(x: x, y: center + amplitude))
                    }
                }
                .stroke(accent.opacity(0.68), lineWidth: 1)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black.opacity(0.32)))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }
}

struct LanePill: View {
    let color: Color
    let x: CGFloat
    let width: CGFloat
    let y: CGFloat
    let label: String

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(color.opacity(0.86))
            .frame(width: width, height: 13)
            .overlay(Text(label).font(.system(size: 7, weight: .black)).foregroundStyle(.black))
            .offset(x: x, y: y)
    }
}

struct EditableLanePill: View {
    @EnvironmentObject private var state: StudioState
    let color: Color
    let x: CGFloat
    let width: CGFloat
    let y: CGFloat
    let label: String
    let overlayID: UUID
    let start: Double
    let end: Double
    let trackWidth: CGFloat
    let inspectorAnchor: String
    let update: (Double, Double) -> Void
    @State private var moveInitial: (start: Double, end: Double)?
    @State private var edgeInitial: (start: Double, end: Double)?
    @State private var bodyCursorPushed = false
    @State private var edgeCursorPushed = false
    @State private var activeDragMode: LaneDragMode?

    private enum LaneDragMode {
        case move
        case leftEdge
        case rightEdge
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(0.86))
                .frame(width: max(5, width), height: 10)
                .overlay(Text(label).font(.system(size: 7, weight: .black)).foregroundStyle(.black))
                .overlay(alignment: .leading) { edgeHandle(isLeft: true) }
                .overlay(alignment: .trailing) { edgeHandle(isLeft: false) }
        }
        .frame(width: max(width, 18), height: 12, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            state.revealInspectorAnchor(inspectorAnchor)
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                let controlWidth = max(CGFloat(18), width)
                let nearEdge = location.x <= 20 || location.x >= controlWidth - 20
                if nearEdge {
                    if bodyCursorPushed {
                        NSCursor.pop()
                        bodyCursorPushed = false
                    }
                    if !edgeCursorPushed {
                        NSCursor.resizeLeftRight.push()
                        edgeCursorPushed = true
                    }
                } else {
                    if edgeCursorPushed {
                        NSCursor.pop()
                        edgeCursorPushed = false
                    }
                    if !bodyCursorPushed {
                        NSCursor.openHand.push()
                        bodyCursorPushed = true
                    }
                }
            case .ended:
                if bodyCursorPushed {
                    NSCursor.pop()
                    bodyCursorPushed = false
                }
                if edgeCursorPushed {
                    NSCursor.pop()
                    edgeCursorPushed = false
                }
            }
        }
        // One recognizer owns movement and both edge-resize zones. Nested edge
        // gestures look correct but the parent pill otherwise wins the initial
        // mouse-down, making lane resizing physically unreachable in real use.
        .highPriorityGesture(DragGesture(minimumDistance: 1).onChanged { value in
            beginLaneDragIfNeeded(startLocation: value.startLocation)
            if activeDragMode == .move {
                if UIProbeTimelineDiagnostics.overlayMoveTranslations.count < 40 {
                    UIProbeTimelineDiagnostics.overlayMoveTranslations.append(Double(value.translation.width))
                    UIProbeTimelineDiagnostics.overlayMoveLocationDeltas.append(Double(value.location.x - value.startLocation.x))
                }
                UIProbeTimelineDiagnostics.overlayMoveLastStartLocationX = Double(value.startLocation.x)
                UIProbeTimelineDiagnostics.overlayMoveLastWidth = Double(width)
                UIProbeTimelineDiagnostics.overlayMoveLastTrackWidth = Double(trackWidth)
            }
            applyLaneDrag(translationX: value.translation.width, countProbeEvent: true)
        }.onEnded { value in
            // A physical drag can deliver only mouse-down/up plus its final
            // position when macOS coalesces the intermediate stream. Initialize
            // and apply that final absolute translation here as well; otherwise
            // fast real-world drags undershoot even though the pill was hit.
            beginLaneDragIfNeeded(startLocation: value.startLocation)
            let finalTranslationX = effectiveDragTranslationX(value)
            if activeDragMode == .move {
                UIProbeTimelineDiagnostics.overlayMoveFinalTranslationX = Double(value.translation.width)
                UIProbeTimelineDiagnostics.overlayMoveFinalLocationDeltaX = Double(value.location.x - value.startLocation.x)
                UIProbeTimelineDiagnostics.overlayMoveLastStartLocationX = Double(value.startLocation.x)
                UIProbeTimelineDiagnostics.overlayMoveLastWidth = Double(width)
                UIProbeTimelineDiagnostics.overlayMoveLastTrackWidth = Double(trackWidth)
            }
            applyLaneDrag(translationX: finalTranslationX, countProbeEvent: false)
            let mode = activeDragMode
            if moveInitial != nil || edgeInitial != nil {
                NSCursor.pop()
            }
            moveInitial = nil
            edgeInitial = nil
            activeDragMode = nil
            state.clearSnappingGuide()
            if mode != nil {
                state.finishOverlayTimingGesture()
            }
        })
        .onDisappear {
            if moveInitial != nil {
                NSCursor.pop()
                moveInitial = nil
            }
            if edgeInitial != nil {
                NSCursor.pop()
                edgeInitial = nil
            }
            if bodyCursorPushed {
                NSCursor.pop()
                bodyCursorPushed = false
            }
            if edgeCursorPushed {
                NSCursor.pop()
                edgeCursorPushed = false
            }
        }
        .offset(x: x, y: y)
    }

    private func beginLaneDragIfNeeded(startLocation: CGPoint) {
        guard activeDragMode == nil else { return }
        let controlWidth = max(CGFloat(18), width)
        if startLocation.x <= 20 {
            activeDragMode = .leftEdge
            state.beginTimelineEdit()
            edgeInitial = (start, end)
            NSCursor.resizeLeftRight.push()
        } else if startLocation.x >= controlWidth - 20 {
            activeDragMode = .rightEdge
            state.beginTimelineEdit()
            edgeInitial = (start, end)
            NSCursor.resizeLeftRight.push()
        } else {
            activeDragMode = .move
            state.beginTimelineEdit()
            moveInitial = (start, end)
            NSCursor.closedHand.push()
        }
    }

    private func applyLaneDrag(translationX: CGFloat, countProbeEvent: Bool) {
        let delta = Double(translationX / max(1, trackWidth)) * state.duration
        switch activeDragMode {
        case .move:
            if countProbeEvent { UIProbeTimelineDiagnostics.overlayMoveDragCount += 1 }
            guard let initial = moveInitial else { return }
            let length = max(0.05, initial.end - initial.start)
            let maximumStart = max(0, state.duration - length)
            let proposedStart = max(0, min(initial.start + delta, maximumStart))
            let snapped = state.snapMovingOverlayRange(id: overlayID, start: proposedStart, end: proposedStart + length, threshold: snapThreshold)
            let clampedStart = max(0, min(snapped.start, maximumStart))
            update(clampedStart, clampedStart + length)
        case .leftEdge:
            if countProbeEvent { UIProbeTimelineDiagnostics.overlayEdgeDragCount += 1 }
            guard let initial = edgeInitial else { return }
            let proposed = max(0, min(initial.start + delta, initial.end - minimumLength))
            let snapped = state.snapOverlayEdge(id: overlayID, proposedTime: proposed, threshold: snapThreshold)
            update(snapped, initial.end)
        case .rightEdge:
            if countProbeEvent { UIProbeTimelineDiagnostics.overlayEdgeDragCount += 1 }
            guard let initial = edgeInitial else { return }
            let proposed = max(initial.start + minimumLength, min(initial.end + delta, state.duration))
            let snapped = state.snapOverlayEdge(id: overlayID, proposedTime: proposed, threshold: snapThreshold)
            update(initial.start, snapped)
        case nil:
            break
        }
    }

    private var snapThreshold: Double {
        // Keep snapping spatial: eight screen points regardless of project
        // length or timeline magnification.
        max(0.025, 8 * state.duration / Double(max(1, trackWidth)))
    }

    private var minimumLength: Double {
        min(0.12, max(0.05, state.duration / 100))
    }

    private func edgeHandle(isLeft: Bool) -> some View {
        ZStack(alignment: isLeft ? .leading : .trailing) {
            Color.clear
            RoundedRectangle(cornerRadius: 2)
                .fill(.white.opacity(0.45))
                .frame(width: 3, height: 7)
        }
        .frame(width: 20, height: 12)
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active:
                if !edgeCursorPushed {
                    NSCursor.resizeLeftRight.push()
                    edgeCursorPushed = true
                }
            case .ended:
                if edgeCursorPushed {
                    NSCursor.pop()
                    edgeCursorPushed = false
                }
            }
        }
        // Hit-testing stays on the parent pill whose unified gesture decides
        // whether the press began in this visual edge zone.
        .allowsHitTesting(false)
    }
}


/// Monochrome checkbox presentation used throughout the inspector. Native
/// macOS checkbox chrome always uses the system accent color, which breaks the
/// total-black/white editor theme; this style preserves the same compact
/// checkbox anatomy while drawing the checked state in white/black.
private struct MonoCheckboxToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(configuration.isOn ? accent : Color.white.opacity(0.045))
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .stroke(configuration.isOn ? accent : stroke, lineWidth: 0.8)
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .black))
                            .foregroundStyle(.black)
                    }
                }
                .frame(width: 14, height: 14)
                configuration.label
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct InspectorView: View {
    @EnvironmentObject private var state: StudioState
    var compact = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("INSPECTOR").font(.system(size: 10, weight: .heavy)).foregroundStyle(.secondary).tracking(1.2)
                    RecordingInspector()
                    CanvasInspector()
                    ClipInspector()
                    ZoomInspector().id("inspector-zoom")
                    CameraInspector().id("inspector-camera")
                    MaskInspector().id("inspector-mask")
                    CursorInspector().id("inspector-cursor")
                    TitleCardInspector()
                    AnnotationInspector()
                    ShortcutInspector()
                    CaptionInspector().id("inspector-caption")
                    AudioInspector()
                    ExportInspector()
                }
                // A vertical ScrollView otherwise lets flexible controls such
                // as sliders choose an oversized ideal width; constrain the
                // content column itself so controls cannot overflow both edges
                // of the fixed inspector.
                .frame(width: compact ? 244 : 276, alignment: .leading)
                .padding(compact ? 10 : 14)
            }
            .onChange(of: state.inspectorScrollRequestID) {
                guard let anchor = state.inspectorScrollAnchor else { return }
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo(anchor, anchor: .center)
                }
            }
        }
        .frame(width: compact ? 264 : 304)
        .background(panel.opacity(0.78))
        .toggleStyle(MonoCheckboxToggleStyle())
    }
}

private func openPrivacySettings(pane: String) {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
    NSWorkspace.shared.open(url)
}


private struct RecordingModePicker: View {
    @Binding var selection: RecordingCaptureMode

    var body: some View {
        HStack(spacing: 4) {
            ForEach(RecordingCaptureMode.allCases, id: \.self) { mode in
                Button {
                    selection = mode
                } label: {
                    Text(mode.rawValue.capitalized)
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selection == mode ? accent : Color.white.opacity(0.055))
                        )
                        .foregroundStyle(selection == mode ? Color.black : Color.white)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("recording.mode.\(mode.rawValue)")
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.035)))
    }
}

struct RecordingInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Recording") {
            RecordingModePicker(selection: $state.settings.recordingMode)
            if state.settings.recordingMode != .window, !state.availableDisplays.isEmpty {
                Picker("Display", selection: $state.settings.recordingDisplayID) {
                    ForEach(state.availableDisplays) { display in
                        Text("\(display.name) · \(display.width)×\(display.height)").tag(display.id)
                    }
                }
            }
            if state.settings.recordingMode == .window {
                HStack {
                    Picker("Window", selection: $state.settings.recordingWindowID) {
                        ForEach(state.availableWindows) { window in
                            Text("\(window.ownerName) — \(window.title)").tag(window.id)
                        }
                    }
                    Button("Refresh") { state.refreshRecordingInputs() }.buttonStyle(StudioButtonStyle(compact: true))
                }
                if state.availableWindows.isEmpty {
                    Text("Refresh windows before recording a specific app.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Button("Select area", action: state.selectRecordingArea)
                .buttonStyle(StudioButtonStyle(compact: true))
            if state.settings.recordingMode == .area {
                SliderRow(title: "Area X", value: $state.settings.recordingAreaX, range: 0...1)
                SliderRow(title: "Area Y", value: $state.settings.recordingAreaY, range: 0...1)
                SliderRow(title: "Area width", value: $state.settings.recordingAreaWidth, range: 0.05...1)
                SliderRow(title: "Area height", value: $state.settings.recordingAreaHeight, range: 0.05...1)
            }
            if state.recoverableRecordingURL != nil {
                Button("Recover interrupted recording", action: state.recoverInterruptedRecording)
                    .buttonStyle(StudioButtonStyle(prominent: true, compact: true))
            }
            Text("Speaker notes").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            TextField("Teleprompter notes", text: $state.settings.speakerNotes, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("inspector.speaker-notes")
            Stepper("Countdown: \(state.settings.recordingCountdownSeconds)s", value: $state.settings.recordingCountdownSeconds, in: 0...20)
            Picker("Capture FPS", selection: $state.settings.recordingFrameRate) {
                Text("24").tag(24.0)
                Text("30").tag(30.0)
                Text("60").tag(60.0)
                Text("120").tag(120.0)
            }
            SliderRow(title: "Resolution scale", value: $state.settings.recordingResolutionScale, range: 0.25...1)
            Picker("Capture codec", selection: $state.settings.recordingCodec) {
                Text("H.264").tag("h264")
                Text("HEVC").tag("hevc")
            }.pickerStyle(.segmented)
            SliderRow(title: "Capture quality", value: $state.settings.recordingQuality, range: 0.3...1)
            SliderRow(title: "Auto stop seconds", value: $state.settings.recordingDurationLimit, range: 0...600)
            Toggle("Semantic UI metadata", isOn: $state.settings.semanticUIElementCaptureEnabled)
            if state.settings.semanticUIElementCaptureEnabled && !AccessibilityElementInspector.isTrusted(prompt: false) {
                Text("Accessibility access is off; recording falls back to pixel hover analysis.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2...4)
                Button("Enable Accessibility access") {
                    _ = AccessibilityElementInspector.isTrusted(prompt: true)
                }.buttonStyle(StudioButtonStyle(compact: true))
            }
            Toggle("Push-to-talk microphone", isOn: $state.settings.pushToTalkEnabled)
            if state.settings.pushToTalkEnabled {
                Picker("Push-to-talk key", selection: $state.settings.pushToTalkKeyCode) {
                    Text("Right Option").tag(61.0)
                    Text("Left Option").tag(58.0)
                    Text("Space").tag(49.0)
                }
            }
            Toggle("Speaker notes visible", isOn: $state.settings.speakerNotesShown)
            Toggle("Recording controls visible", isOn: $state.settings.recordingControlsShown)
            Toggle("Dim outside area selection", isOn: $state.settings.recordingAreaCoverShown)
            Toggle("Hide desktop icons/content", isOn: $state.settings.hideDesktopContent)
            Toggle("Hide editor while recording", isOn: $state.settings.hideAppWhileRecording)
            if !state.availableMicrophones.isEmpty {
                Picker("Microphone", selection: $state.settings.microphoneDeviceID) {
                    Text("Default").tag("")
                    ForEach(state.availableMicrophones) { device in Text(device.name).tag(device.id) }
                }
            }
            if !state.availableCameras.isEmpty {
                Picker("Camera device", selection: $state.settings.cameraDeviceID) {
                    Text("Default").tag("")
                    ForEach(state.availableCameras) { device in Text(device.name).tag(device.id) }
                }
            }
            Button("Refresh devices") { state.refreshRecordingInputs() }.buttonStyle(StudioButtonStyle(compact: true))
            Text("Permissions").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Button("Screen") { openPrivacySettings(pane: "Privacy_ScreenCapture") }.buttonStyle(StudioButtonStyle(compact: true))
                Button("Input") { openPrivacySettings(pane: "Privacy_ListenEvent") }.buttonStyle(StudioButtonStyle(compact: true))
                Button("Accessibility") { openPrivacySettings(pane: "Privacy_Accessibility") }.buttonStyle(StudioButtonStyle(compact: true))
            }
            Text("Hotkeys: ⌥Space pause/resume · ⇧⌘M marker · ⇧⌘. stop")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(3...6)
        }
    }
}

struct CanvasInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Canvas") {
            SliderRow(title: "Padding", value: state.canvasSliderBinding(\.padding), range: 0...180)
            SliderRow(title: "Radius", value: state.canvasSliderBinding(\.cornerRadius), range: 0...96)
            SliderRow(title: "Shadow", value: state.canvasSliderBinding(\.shadow), range: 0...1)
            Picker("Preset", selection: Binding(get: { state.settings.visualPreset }, set: { state.applyVisualPreset($0) })) {
                Text("Amulet black").tag("studio-dark")
                Text("Clean light").tag("clean-light")
                Text("Social bold").tag("social-bold")
                Text("Minimal").tag("minimal")
                Text("Presentation").tag("presentation")
                Text("Warm sunset").tag("warm-sunset")
                Text("Paper docs").tag("paper-docs")
                Text("Neon launch").tag("neon-launch")
                Text("Forest webinar").tag("forest-webinar")
                Text("Mono minimal").tag("mono-minimal")
                Text("Waves creator").tag("waves-creator")
                Text("Orbit launch").tag("orbit-launch")
            }
            HStack {
                Button("Save preset", action: state.saveCurrentSettingsAsPreset).buttonStyle(StudioButtonStyle(compact: true))
                if !state.customPresetNames.isEmpty {
                    Menu("Custom") {
                        ForEach(state.customPresetNames, id: \.self) { name in
                            Button(name) { state.applyCustomPreset(name) }
                        }
                        Divider()
                        Button("Push presets to server") { state.syncCustomPresets(direction: "push") }
                        Button("Pull presets from server") { state.syncCustomPresets(direction: "pull") }
                        Divider()
                        ForEach(state.customPresetNames, id: \.self) { name in
                            Button("Delete \(name)", role: .destructive) { state.removeCustomPreset(name) }
                        }
                    }
                    .buttonStyle(StudioButtonStyle(compact: true))
                }
            }
            Picker("Backdrop", selection: $state.settings.backgroundStyle) {
                ForEach(BackgroundRenderStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Device frame", selection: $state.settings.deviceFrame) {
                ForEach(DeviceFrameStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if state.settings.deviceFrame != .none {
                SliderRow(title: "Frame rotation", value: state.canvasSliderBinding(\.deviceFrameRotation), range: -18...18)
                SliderRow(title: "Frame yaw", value: state.canvasSliderBinding(\.deviceFrameYaw), range: -1...1)
                SliderRow(title: "Frame pitch", value: state.canvasSliderBinding(\.deviceFramePitch), range: -1...1)
                Picker("Frame motion", selection: $state.settings.deviceFrameMotion) {
                    Text("Still").tag("none")
                    Text("Float").tag("float")
                    Text("Orbit").tag("orbit")
                }
                if state.settings.deviceFrameMotion != "none" {
                    SliderRow(title: "Motion amount", value: state.canvasSliderBinding(\.deviceFrameMotionAmount), range: 0...1)
                    SliderRow(title: "Motion speed", value: state.canvasSliderBinding(\.deviceFrameMotionSpeed), range: 0.05...1.5)
                }
            }
            ColorField(title: "Background", hex: $state.settings.backgroundHex)
            ColorField(title: "Gradient", hex: $state.settings.backgroundGradientHex)
            HStack {
                Button("Image", action: state.chooseBackgroundImage).buttonStyle(StudioButtonStyle(compact: true))
                Button("Clear image", action: state.clearBackgroundImage).buttonStyle(StudioButtonStyle(compact: true)).disabled(state.settings.backgroundImagePath == nil)
            }
            HStack {
                Button("Color LUT", action: state.chooseColorLUT).buttonStyle(StudioButtonStyle(compact: true))
                Button("Clear LUT", action: state.clearColorLUT).buttonStyle(StudioButtonStyle(compact: true)).disabled(state.settings.colorLUTPath == nil)
            }
            if let lut = state.settings.colorLUTPath {
                Text(URL(fileURLWithPath: lut).lastPathComponent).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            }
            Toggle("Microphone", isOn: $state.settings.microphoneEnabled)
            Toggle("Camera", isOn: $state.settings.cameraEnabled)
            if state.settings.cameraEnabled {
                SliderRow(title: "Camera delay", value: $state.settings.cameraDelay, range: -0.5...0.5)
                Button("Measure camera delay") { state.measureCameraDelay() }.buttonStyle(StudioButtonStyle(compact: true))
            }
            Toggle("Cursor", isOn: $state.settings.cursorEnabled)
            Toggle("Click sounds", isOn: $state.settings.clickSoundsEnabled)
            Toggle("Captions", isOn: $state.settings.captionsEnabled)
            Picker("Clip transition", selection: Binding(
                get: { state.settings.clipTransitionStyle },
                set: { state.setClipTransitionStyle($0) }
            )) {
                Text("Cut").tag("cut")
                Text("Crossfade overlap").tag("crossfade")
                Text("Dip to black").tag("fade")
                Text("Flash").tag("flash")
                Text("Blur").tag("blur")
            }
            if state.settings.clipTransitionStyle != "cut" {
                SliderRow(title: "Transition seconds", value: Binding(
                    get: { state.settings.clipTransitionDuration },
                    set: { state.setClipTransitionDuration($0) }
                ), range: 0.12...1.5, onEditingChanged: { editing in
                    if editing {
                        state.beginClipTransitionDurationGesture()
                    } else {
                        state.endClipTransitionDurationGesture()
                    }
                })
            }
            if state.settings.clipTransitionStyle == "crossfade" {
                Text("Crossfade overlaps adjacent clips on parallel render lanes. Unlike dip/flash effects, the overlapped time is shared by both clips and shortens the total timeline.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2...5)
            }
            Button("Apply canvas") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
        }
    }
}

struct ClipInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Clip") {
            if let id = state.selectedClipID, let index = state.clips.firstIndex(where: { $0.id == id }) {
                let clip = state.clips[index]
                Text(URL(fileURLWithPath: clip.mediaPath).lastPathComponent).font(.system(size: 11, weight: .bold)).lineLimit(1)
                SliderRow(title: "Source start", value: Binding(
                    get: { state.clips[index].sourceStart },
                    set: { newValue in state.updateClip(id) { clip in clip.sourceStart = newValue } }
                ), range: 0...state.mediaDurationLimit(for: clip), onEditingChanged: { editing in
                    if editing { state.beginClipTimingGesture(clipID: id) } else { state.endClipTimingGesture(clipID: id) }
                })
                SliderRow(title: "Source end", value: Binding(
                    get: { state.clips[index].sourceEnd },
                    set: { newValue in state.updateClip(id) { clip in clip.sourceEnd = newValue } }
                ), range: 0...state.mediaDurationLimit(for: clip), onEditingChanged: { editing in
                    if editing { state.beginClipTimingGesture(clipID: id) } else { state.endClipTimingGesture(clipID: id) }
                })
                SliderRow(title: "Speed", value: Binding(
                    get: { state.clips[index].speed },
                    set: { newValue in state.updateClip(id) { clip in clip.speed = newValue } }
                ), range: 0.25...4, onEditingChanged: { editing in
                    if editing { state.beginClipTimingGesture(clipID: id) } else { state.endClipTimingGesture(clipID: id) }
                })
                Toggle("Muted", isOn: Binding(
                    get: { state.clips[index].muted },
                    set: { newValue in
                        state.beginTimelineEdit()
                        state.updateClip(id) { clip in clip.muted = newValue }
                    }
                ))
                SliderRow(title: "Volume", value: Binding(
                    get: { state.clips[index].volume },
                    set: { newValue in state.updateClip(id) { clip in clip.volume = newValue } }
                ), range: 0...2, onEditingChanged: { editing in
                    if editing { state.beginTimelineEdit() }
                })
                SliderRow(title: "Fade in", value: Binding(
                    get: { state.clips[index].fadeIn },
                    set: { newValue in state.updateClip(id) { clip in clip.fadeIn = newValue } }
                ), range: 0...3, onEditingChanged: { editing in
                    if editing { state.beginTimelineEdit() }
                })
                SliderRow(title: "Fade out", value: Binding(
                    get: { state.clips[index].fadeOut },
                    set: { newValue in state.updateClip(id) { clip in clip.fadeOut = newValue } }
                ), range: 0...3, onEditingChanged: { editing in
                    if editing { state.beginTimelineEdit() }
                })
                if index + 1 < state.clips.count {
                    let boundaryStyle = state.boundaryTransitionStyle(at: index)
                    Picker("Transition next", selection: Binding(
                        get: { boundaryStyle },
                        set: { state.setClipBoundaryTransitionStyle(clipID: id, style: $0) }
                    )) {
                        Text("Cut").tag("cut")
                        Text("Dip").tag("fade")
                        Text("Flash").tag("flash")
                        Text("Blur").tag("blur")
                        Text("Crossfade overlap").tag("crossfade")
                    }
                    .pickerStyle(.menu)
                    .font(.system(size: 10.5, weight: .semibold))
                    if state.clips[index].transitionAfter != nil || state.clips[index].transitionDurationAfter != nil {
                        Button("Use project transition") { state.resetClipBoundaryTransition(clipID: id) }
                            .buttonStyle(StudioButtonStyle(compact: true))
                    }
                    if boundaryStyle != "cut" {
                        let isCrossfade = boundaryStyle == "crossfade" || boundaryStyle == "overlap"
                        SliderRow(title: isCrossfade ? "Overlap next" : "Transition next seconds", value: Binding(
                            get: { state.boundaryTransitionDuration(at: index) },
                            set: { state.setClipBoundaryTransitionDuration(clipID: id, value: $0) }
                        ), range: 0.12...1.5, onEditingChanged: { editing in
                            if editing {
                                state.beginClipOverlapGesture(clipID: id)
                            } else {
                                state.endClipOverlapGesture(clipID: id)
                            }
                        })
                        Text(isCrossfade ? "This boundary uses structural overlap: both clips decode simultaneously and the timeline shortens." : "This boundary overrides the project-wide transition while leaving adjacent edges untouched.")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2...4)
                    }
                }
                HStack {
                    Button("Delete") { state.deleteClip(id) }.buttonStyle(StudioButtonStyle(danger: true, compact: true)).disabled(state.clips.count <= 1)
                    Button("Heal next") { state.mergeSelectedWithNext() }.buttonStyle(StudioButtonStyle(compact: true))
                }
                HStack {
                    Button("Move left") { state.moveSelectedClip(by: -1) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(index == 0)
                    Button("Move right") { state.moveSelectedClip(by: 1) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(index >= state.clips.count - 1)
                }
            } else {
                Text("Select a clip in the timeline.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }
}

struct ZoomInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Zooms") {
            SliderRow(title: "Auto sensitivity", value: $state.settings.autoZoomSensitivity, range: 0...1)
            SliderRow(title: "Preferred depth", value: $state.settings.autoZoomPreferredScale, range: 1.25...3.5)
            Button("Regenerate automatic zooms", action: state.generateAutoZooms)
                .buttonStyle(StudioButtonStyle(compact: true))
                .disabled(!state.canEdit || state.interactionEvents.isEmpty)
            if state.zooms.isEmpty {
                EmptyInspectorText("No zoom moments yet.")
            } else {
                ForEach($state.zooms) { $zoom in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "plus.magnifyingglass", color: orange, title: "\(formatTime(zoom.start)) – \(formatTime(zoom.end))") {
                            state.removeZoom(zoom.id)
                        }
                        SliderRow(title: "Scale", value: $zoom.scale, range: 1.05...3.0)
                        SliderRow(title: "Start", value: $zoom.start, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "End", value: $zoom.end, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "Center X", value: $zoom.centerX, range: 0...1)
                        SliderRow(title: "Center Y", value: $zoom.centerY, range: 0...1)
                        Toggle("Follow cursor", isOn: $zoom.followCursor)
                        SliderRow(title: "Follow dead zone", value: $zoom.followDeadZone, range: 0...0.45)
                        SliderRow(title: "Zoom-in seconds", value: $zoom.transitionIn, range: 0...2.5)
                        SliderRow(title: "Zoom-out seconds", value: $zoom.transitionOut, range: 0...2.5)
                        Toggle("Stay inside recording", isOn: $zoom.staysInRecording)
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply zooms") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct CameraInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Camera layouts") {
            if state.cameraLayouts.isEmpty {
                EmptyInspectorText("No camera layouts. Record with Camera enabled or add a layout.")
            } else {
                ForEach($state.cameraLayouts) { $layout in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "person.crop.rectangle", color: accent, title: "\(formatTime(layout.start)) – \(formatTime(layout.end))") {
                            state.cameraLayouts.removeAll { $0.id == layout.id }
                            state.refreshComposition()
                        }
                        Picker("Mode", selection: $layout.mode) {
                            ForEach(CameraLayoutMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        Picker("Anchor", selection: $layout.anchor) {
                            ForEach(CameraAnchor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Picker("Look", selection: $layout.colorPreset) {
                            ForEach(CameraColorPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        SliderRow(title: "Size", value: $layout.size, range: 0.08...0.6)
                        SliderRow(title: "Radius", value: $layout.cornerRadius, range: 0...48)
                        SliderRow(title: "Opacity", value: $layout.opacity, range: 0.2...1)
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply camera") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct MaskInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Privacy masks") {
            TextField("Custom phrases, comma separated", text: $state.sensitiveCustomPhrases)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 10))
            HStack {
                Button(state.isScanningSensitive ? "Scanning…" : "Auto scan") { state.scanSensitiveData() }
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(!state.canEdit || state.isScanningSensitive)
                Button("Read text") { state.readTextAtPlayhead() }
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(!state.canEdit)
                Button("Add mask") { state.addMask() }
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(!state.canEdit)
            }
            HStack {
                TextField("Search video text", text: $state.screenSearchQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10))
                Button(state.isSearchingScreenText ? "…" : "Find") { state.searchScreenText() }
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(!state.canEdit || state.isSearchingScreenText)
            }
            if !state.screenTextMatches.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(state.screenTextMatches.prefix(5)) { match in
                        Button(action: { state.seekToScreenTextMatch(match) }) {
                            Text("\(formatTime(match.time))  \(match.text)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }.buttonStyle(.plain)
                    }
                }
            }
            if state.masks.isEmpty {
                EmptyInspectorText("No masks. Add one to hide sensitive content.")
            } else {
                ForEach($state.masks) { $mask in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "eye.slash", color: maskAccent, title: "\(formatTime(mask.start)) – \(formatTime(mask.end))") {
                            state.masks.removeAll { $0.id == mask.id }
                            state.refreshComposition()
                        }
                        Picker("Kind", selection: $mask.kind) {
                            ForEach(MaskKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        SliderRow(title: "X", value: $mask.x, range: 0...1)
                        SliderRow(title: "Y", value: $mask.y, range: 0...1)
                        SliderRow(title: "Width", value: $mask.width, range: 0.02...1)
                        SliderRow(title: "Height", value: $mask.height, range: 0.02...1)
                        SliderRow(title: "Strength", value: $mask.strength, range: 4...44)
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply masks") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct CursorInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Cursor") {
            Toggle("Show re-rendered cursor", isOn: $state.settings.cursorEnabled)
            Toggle("Smooth path", isOn: $state.settings.cursorSmoothing)
            SliderRow(title: "Cursor scale", value: $state.settings.cursorScale, range: 0.5...3)
            SliderRow(title: "Smoothing amount", value: $state.settings.cursorSmoothingAmount, range: 0...1)
            Toggle("Hide while idle", isOn: $state.settings.cursorHideWhenIdle)
            SliderRow(title: "Idle delay", value: $state.settings.cursorIdleDelay, range: 0.5...8)
            Toggle("Tilt with motion", isOn: $state.settings.cursorTiltWithMotion)
            Picker("Cursor emphasis", selection: $state.settings.cursorEmphasis) {
                Text("Off").tag("none")
                Text("Halo").tag("halo")
                Text("Spotlight").tag("spotlight")
            }
            if state.settings.cursorEmphasis != "none" {
                SliderRow(title: "Emphasis radius", value: $state.settings.cursorEmphasisRadius, range: 0.04...0.3)
                SliderRow(title: state.settings.cursorEmphasis == "spotlight" ? "Dim amount" : "Halo strength", value: $state.settings.cursorEmphasisDim, range: 0...0.85)
                if state.settings.cursorEmphasis == "halo" {
                    ColorField(title: "Halo color", hex: $state.settings.cursorEmphasisColorHex)
                }
            }
            Toggle("Click effects", isOn: $state.settings.clickEffects)
            Picker("Click style", selection: $state.settings.clickEffectStyle) {
                Text("Ripple").tag("ripple")
                Text("Pulse").tag("pulse")
                Text("Press").tag("press")
                Text("Ring").tag("ring")
                Text("Burst").tag("burst")
                Text("Glow").tag("glow")
                Text("Square").tag("square")
                Text("Double").tag("double")
                Text("Spark").tag("spark")
            }
            ColorField(title: "Click color", hex: $state.settings.clickEffectColorHex)
            Toggle("Click sounds", isOn: $state.settings.clickSoundsEnabled)
            if state.settings.clickSoundsEnabled {
                Picker("Click sound", selection: $state.settings.clickSoundStyle) {
                    Text("Soft").tag("soft")
                    Text("Tick").tag("tick")
                    Text("Pop").tag("pop")
                    Text("Wood").tag("wood")
                    Text("Bubble").tag("bubble")
                    Text("Mechanical").tag("mechanical")
                    Text("Deep").tag("deep")
                    Text("Snap").tag("snap")
                }
                SliderRow(title: "Sound volume", value: $state.settings.clickSoundVolume, range: 0...2)
                HStack {
                    Button("Custom sound", action: state.chooseClickSoundSample)
                        .buttonStyle(StudioButtonStyle(compact: true))
                    Button("Clear sound", action: state.clearClickSoundSample)
                        .buttonStyle(StudioButtonStyle(compact: true))
                        .disabled(state.settings.clickSoundCustomPath.isEmpty)
                }
                if !state.settings.clickSoundCustomPath.isEmpty {
                    Text(URL(fileURLWithPath: state.settings.clickSoundCustomPath).lastPathComponent)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            HStack {
                Button("Custom cursor", action: state.chooseCustomCursorImage)
                    .buttonStyle(StudioButtonStyle(compact: true))
                Button("Clear", action: state.clearCustomCursorImage)
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(state.settings.cursorCustomImagePath.isEmpty)
            }
            if !state.settings.cursorCustomImagePath.isEmpty {
                Text(URL(fileURLWithPath: state.settings.cursorCustomImagePath).lastPathComponent)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                SliderRow(title: "Hotspot X", value: $state.settings.cursorHotspotX, range: 0...1)
                SliderRow(title: "Hotspot Y", value: $state.settings.cursorHotspotY, range: 0...1)
            }
            Divider().overlay(stroke)
            HStack {
                Button("Add") { state.addCursorSegment() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Hide range") { state.addCursorSegment(hidden: true) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            }
            if state.cursorSegments.isEmpty {
                EmptyInspectorText("No cursor ranges. Default cursor uses recorded pointer motion.")
            } else {
                ForEach($state.cursorSegments) { $segment in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "cursorarrow", color: accent, title: "\(formatTime(segment.start)) – \(formatTime(segment.end))") {
                            state.cursorSegments.removeAll { $0.id == segment.id }
                            state.refreshComposition()
                        }
                        Toggle("Hidden", isOn: $segment.hidden)
                        Picker("Style", selection: $segment.style) {
                            ForEach(CursorVisualStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        SliderRow(title: "Scale", value: $segment.scale, range: 0.5...3)
                        SliderRow(title: "Rotation", value: $segment.rotation, range: -180...180)
                        SliderRow(title: "Start", value: $segment.start, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "End", value: $segment.end, range: 0...max(state.duration, 0.01))
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply cursor") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct TitleCardInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Title cards") {
            HStack {
                Button("Intro") { state.addTitleCard(template: .intro) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Lower") { state.addTitleCard(template: .lowerThird) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Outro") { state.addTitleCard(template: .outro) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            }
            if state.titleCards.isEmpty {
                EmptyInspectorText("No branded intro, lower-third or outro cards yet.")
            } else {
                ForEach($state.titleCards) { $card in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "rectangle.and.text.magnifyingglass", color: orange, title: "\(formatTime(card.start)) – \(formatTime(card.end))") {
                            state.removeTitleCard(card.id)
                        }
                        Picker("Template", selection: Binding(
                            get: { card.template },
                            set: { state.setTitleCardTemplate(card.id, $0) }
                        )) {
                            ForEach(TitleCardTemplate.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        TextField("Title", text: $card.title)
                            .textFieldStyle(.roundedBorder)
                        TextField("Subtitle", text: $card.subtitle)
                            .textFieldStyle(.roundedBorder)
                        ColorField(title: "Accent", hex: $card.accentHex)
                        SliderRow(title: "Start", value: $card.start, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "End", value: $card.end, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "X", value: $card.x, range: 0...1)
                        SliderRow(title: "Y", value: $card.y, range: 0...1)
                        SliderRow(title: "Size", value: $card.size, range: 0.55...2.2)
                        if card.template == .intro || card.template == .outro {
                            SliderRow(title: "Backdrop dim", value: $card.dim, range: 0...0.86)
                        }
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply title cards") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct AnnotationInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Annotations") {
            HStack {
                Button("Text") { state.addAnnotation(kind: .text) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Arrow") { state.addAnnotation(kind: .arrow) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Spotlight") { state.addAnnotation(kind: .spotlight) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            }
            HStack {
                Button("Line") { state.addAnnotation(kind: .line) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Box") { state.addAnnotation(kind: .rectangle) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Ellipse") { state.addAnnotation(kind: .ellipse) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            }
            if state.annotations.isEmpty {
                EmptyInspectorText("No callouts, arrows, shapes, or spotlights yet.")
            } else {
                ForEach($state.annotations) { $annotation in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: annotationIcon(annotation.kind), color: violet, title: "\(formatTime(annotation.start)) – \(formatTime(annotation.end))") {
                            state.removeAnnotation(annotation.id)
                        }
                        Picker("Kind", selection: $annotation.kind) {
                            ForEach(AnnotationKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.menu)
                        Picker("Style", selection: $annotation.style) {
                            ForEach(AnnotationVisualStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        if annotation.kind == .text {
                            TextField("Text", text: $annotation.text)
                                .textFieldStyle(.roundedBorder)
                        }
                        SliderRow(title: "Start", value: $annotation.start, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "End", value: $annotation.end, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "X", value: $annotation.x, range: 0...1)
                        SliderRow(title: "Y", value: $annotation.y, range: 0...1)
                        if annotation.kind == .arrow || annotation.kind == .line {
                            SliderRow(title: annotation.kind == .arrow ? "Arrow end X" : "Line end X", value: $annotation.endX, range: 0...1)
                            SliderRow(title: annotation.kind == .arrow ? "Arrow end Y" : "Line end Y", value: $annotation.endY, range: 0...1)
                        }
                        if annotation.kind == .spotlight || annotation.kind == .rectangle || annotation.kind == .ellipse {
                            SliderRow(title: "Width", value: $annotation.width, range: 0.05...1)
                            SliderRow(title: "Height", value: $annotation.height, range: 0.05...1)
                        }
                        if annotation.kind == .spotlight {
                            SliderRow(title: "Dim", value: $annotation.dim, range: 0...0.9)
                        }
                        SliderRow(title: "Size", value: $annotation.size, range: 0.5...2.5)
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply annotations") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }

    private func annotationIcon(_ kind: AnnotationKind) -> String {
        switch kind {
        case .text: return "text.bubble"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .freehand: return "scribble"
        case .spotlight: return "light.max"
        }
    }
}

struct ShortcutInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Keyboard overlays") {
            HStack {
                Button("Add") { state.addShortcutOverlay() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Auto") { state.generateShortcutOverlays() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit || state.interactionEvents.isEmpty)
            }
            if state.shortcuts.isEmpty {
                EmptyInspectorText("No keyboard overlays.")
            } else {
                ForEach($state.shortcuts) { $overlay in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "keyboard", color: orange, title: "\(formatTime(overlay.start)) – \(formatTime(overlay.end))") {
                            state.shortcuts.removeAll { $0.id == overlay.id }
                            state.refreshComposition()
                        }
                        TextField("Keys", text: $overlay.keys)
                            .textFieldStyle(.roundedBorder)
                        SliderRow(title: "Start", value: $overlay.start, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "End", value: $overlay.end, range: 0...max(state.duration, 0.01))
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply keyboard overlays") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct CaptionInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Captions") {
            HStack {
                Button("Add") { state.addCaption() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Transcribe") { state.transcribe() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit || state.isTranscribing)
                Button("Cut fillers") { state.removeFillerWords() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit || state.transcript.isEmpty)
            }
            HStack {
                Button("Export SRT") { state.exportSRT() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(state.transcript.isEmpty)
                Button("Apply transcript") { state.regenerateCaptionsFromTranscript() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(state.transcript.isEmpty)
            }
            if !state.transcript.isEmpty {
                Text("\(state.transcript.count) transcript words")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                ForEach(0..<min(24, state.transcript.count), id: \.self) { index in
                    HStack(spacing: 6) {
                        Text(formatTime(state.transcript[index].start)).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).frame(width: 38, alignment: .leading)
                        TextField("Word", text: $state.transcript[index].word).textFieldStyle(.roundedBorder)
                    }
                }
            }
            if state.captions.isEmpty {
                EmptyInspectorText("No captions yet.")
            } else {
                ForEach($state.captions) { $caption in
                    VStack(alignment: .leading, spacing: 8) {
                        InspectorItemHeader(icon: "text.bubble", color: violet, title: "\(formatTime(caption.start)) – \(formatTime(caption.end))") {
                            state.captions.removeAll { $0.id == caption.id }
                            state.refreshComposition()
                        }
                        TextField("Caption", text: $caption.text, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                        SliderRow(title: "Start", value: $caption.start, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "End", value: $caption.end, range: 0...max(state.duration, 0.01))
                        SliderRow(title: "Size", value: $caption.fontSize, range: 20...90)
                        SliderRow(title: "Vertical", value: $caption.positionY, range: 0.05...0.95)
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
                Button("Apply captions") { state.refreshComposition() }.buttonStyle(StudioButtonStyle(compact: true))
            }
        }
    }
}

struct AudioInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Audio") {
            Toggle("System audio", isOn: $state.settings.systemAudioEnabled)
            Toggle("Microphone", isOn: $state.settings.microphoneEnabled)
            Toggle("Enhance voice/noise", isOn: $state.settings.enhanceAudio)
            Toggle("Loudness normalization", isOn: $state.settings.audioLoudnessNormalizationEnabled)
            if state.settings.audioLoudnessNormalizationEnabled {
                SliderRow(title: "Target LUFS", value: $state.settings.audioLoudnessTargetLUFS, range: -24 ... -8)
            }
            SliderRow(title: "Noise reduction", value: $state.settings.audioNoiseReductionStrength, range: 0...1)
            Toggle("Auto duck music", isOn: $state.settings.audioDuckingEnabled)
            if state.settings.audioDuckingEnabled {
                SliderRow(title: "Ducked level", value: $state.settings.audioDuckingLevel, range: 0...0.8)
                SliderRow(title: "Attack", value: $state.settings.audioDuckingAttack, range: 0.02...0.8)
                SliderRow(title: "Release", value: $state.settings.audioDuckingRelease, range: 0.05...1.5)
                SliderRow(title: "Hold", value: $state.settings.audioDuckingHold, range: 0...0.8)
            }
            Text("Pause tightening").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            SliderRow(title: "Silence threshold dB", value: $state.settings.pauseTighteningThresholdDB, range: -60 ... -20)
            SliderRow(title: "Minimum pause", value: $state.settings.pauseTighteningMinimumDuration, range: 0.2...2)
            SliderRow(title: "Padding", value: $state.settings.pauseTighteningPadding, range: 0...0.5)
            HStack {
                Button("Add music") { state.importAudioSegment(kind: .music) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button("Voiceover") { state.importAudioSegment(kind: .voiceover) }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
            }
            HStack {
                Button("Tighten pauses") { state.tightenPauses() }.buttonStyle(StudioButtonStyle(compact: true)).disabled(!state.canEdit)
                Button(state.isRecordingVoiceover ? "Stop VO" : "Record VO") { state.toggleVoiceoverRecording() }.buttonStyle(StudioButtonStyle(prominent: state.isRecordingVoiceover, compact: true)).disabled(!state.canEdit)
            }
            if state.audioSegments.isEmpty {
                EmptyInspectorText("No music or voiceover segments yet.")
            } else {
                ForEach($state.audioSegments) { $segment in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(URL(fileURLWithPath: segment.mediaPath).lastPathComponent).font(.system(size: 11, weight: .bold)).lineLimit(1)
                        SliderRow(title: "Volume", value: $segment.volume, range: 0...1.5)
                        SliderRow(title: "Insert at", value: $segment.insertAt, range: 0...max(state.duration, 0.01))
                        HStack(spacing: 6) {
                            Button("Add volume point") { state.addAudioVolumeKeyframe(segmentID: segment.id) }.buttonStyle(StudioButtonStyle(compact: true))
                            if !segment.volumeKeyframes.isEmpty {
                                Button("Clear") { state.clearAudioVolumeAutomation(segmentID: segment.id) }.buttonStyle(StudioButtonStyle(compact: true))
                            }
                        }
                        if !segment.volumeKeyframes.isEmpty {
                            Text("Automation multiplies the main Volume slider; times are relative to the start of this audio segment.")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2...4)
                            ForEach($segment.volumeKeyframes) { $key in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("Point").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Remove") { state.removeAudioVolumeKeyframe(segmentID: segment.id, keyframeID: key.id) }
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .buttonStyle(.plain)
                                    }
                                    SliderRow(title: "Time", value: $key.time, range: 0...max(0.1, (segment.sourceEnd - segment.sourceStart) / max(0.1, segment.speed)))
                                    SliderRow(title: "Gain", value: $key.volume, range: 0...2)
                                }
                                .padding(7)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.025)))
                            }
                        }
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
                }
            }
        }
    }
}

struct ExportInspector: View {
    @EnvironmentObject private var state: StudioState
    var body: some View {
        InspectorBox(title: "Export") {
            Picker("Preset", selection: Binding(
                get: { state.settings.exportPreset },
                set: { state.applyExportPreset($0) }
            )) {
                Text("Studio 1080p").tag("studio-1080p")
                Text("Studio 720p").tag("studio-720p")
                Text("Studio 4K").tag("studio-4k")
                Text("Social square").tag("social-square")
                Text("Social vertical").tag("social-vertical")
                Text("GIF social").tag("gif-social")
            }
            Picker("Format", selection: $state.exportFormat) {
                ForEach(StudioExportFormat.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
            }.pickerStyle(.menu)
            if state.exportFormat == .webm {
                Text("WebM uses VP9 video + Opus audio through FFmpeg; Quality controls VP9 CRF/speed.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else if state.exportFormat == .apng {
                Text("APNG is a looping lossless animated image without audio; FPS strongly affects file size.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Picker("Quality", selection: $state.settings.exportQuality) {
                Text("Draft").tag("low")
                Text("Balanced").tag("medium")
                Text("High").tag("high")
                Text("Studio").tag("studio")
            }
            Picker("Aspect", selection: $state.settings.exportAspectRatio) {
                Text("Source").tag("source")
                Text("16:9").tag("16:9")
                Text("4:3").tag("4:3")
                Text("1:1").tag("1:1")
                Text("4:5").tag("4:5")
                Text("9:16").tag("9:16")
            }
            Toggle("Smart vertical reframe", isOn: $state.settings.exportSmartVerticalReframe)
            Picker("Resolution", selection: $state.settings.exportResolution) {
                Text("Source").tag("source")
                Text("720p").tag("720p")
                Text("1080p").tag("1080p")
                Text("1440p").tag("1440p")
                Text("4K").tag("4k")
            }
            Picker("Codec", selection: $state.settings.exportCodec) {
                Text("H.264").tag("h264")
                Text("HEVC").tag("hevc")
            }.pickerStyle(.segmented)
            Picker("Encoder", selection: $state.settings.exportEncoder) {
                Text("Automatic").tag("automatic")
                Text("Hardware").tag("hardware")
                Text("x264 two-pass").tag("x264-2pass")
            }
            SliderRow(title: "FPS", value: $state.settings.exportFrameRate, range: 10...120)
            SliderRow(title: "Video Mbps (0 auto)", value: $state.settings.exportBitrateMbps, range: 0...60)
            SliderRow(title: "Audio kbps", value: $state.settings.exportAudioBitrateKbps, range: 96...320)
            SliderRow(title: "Keyframe seconds", value: $state.settings.exportKeyframeSeconds, range: 0.5...5)
            Toggle("Hardware acceleration", isOn: $state.settings.exportHardwareAcceleration)
            Toggle("Loop GIF", isOn: $state.settings.exportGIFLoop)
            Toggle("Chapter sidecar", isOn: $state.settings.exportChaptersEnabled)
            if state.previewExportOutputSize.width > 0 {
                let outputSize = state.previewExportOutputSize
                let estimate = ExportEngine.estimatedFileSizeBytes(settings: state.settings, outputSize: outputSize, duration: state.duration)
                Text("Output \(Int(outputSize.width))×\(Int(outputSize.height)) · estimated \(ByteCountFormatter.string(fromByteCount: estimate, countStyle: .file))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            SliderRow(title: "Manual width", value: $state.settings.exportWidth, range: 0...3840)
            SliderRow(title: "Manual height", value: $state.settings.exportHeight, range: 0...2160)
            Text("Manual width/height 0 uses aspect + resolution controls.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            TextField("Self-hosted share server", text: Binding(
                get: { state.shareServerURL },
                set: { state.setShareServerURL($0) }
            ))
            .textFieldStyle(.roundedBorder)
            HStack {
                Button(state.shareServerTokenConfigured ? "Token saved" : "Set token", action: state.configureShareServerToken)
                    .buttonStyle(StudioButtonStyle(compact: true))
                Text("Scripts/share_server.py · use HTTPS in production")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let link = state.localShareLink {
                Text(link).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Button("Add webhook", action: state.configureWebhookDestination)
                    .buttonStyle(StudioButtonStyle(compact: true))
                Button("Refresh plugins", action: state.refreshShareDestinations)
                    .buttonStyle(StudioButtonStyle(compact: true))
            }
            ForEach(state.shareDestinations) { destination in
                HStack(spacing: 6) {
                    Button(destination.name) { state.uploadToShareDestination(destination) }
                        .buttonStyle(StudioButtonStyle(compact: true))
                        .disabled(state.lastExportedURL == nil || !destination.enabled)
                        .lineLimit(1)
                    Menu("Options") {
                        Button("Set bearer token") { state.configureShareDestinationToken(destination) }
                        Button("Remove", role: .destructive) { state.removeShareDestination(destination) }
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 70)
                }
            }
            ForEach(state.sharePluginURLs, id: \.absoluteString) { plugin in
                Button("Plugin: \(plugin.deletingPathExtension().lastPathComponent)") { state.uploadUsingSharePlugin(plugin) }
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(state.lastExportedURL == nil)
            }
            HStack {
                Button("Copy exported file", action: state.copyExportedFileToClipboard)
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(state.lastExportedURL == nil)
                Button("Copy share link", action: state.copyLocalShareLink)
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(state.lastExportedURL == nil)
            }
            HStack {
                Button("Batch MP4+HEVC", action: state.exportBatch)
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(!state.canEdit || state.isExporting)
                Button("Archive project", action: state.exportProjectArchive)
                    .buttonStyle(StudioButtonStyle(compact: true))
                    .disabled(state.projectURL == nil)
            }
        }
    }
}

struct InspectorBox<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).font(.system(size: 12, weight: .bold))
            content
        }
        .font(.system(size: 12))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: StudioTheme.panelRadius, style: .continuous).fill(panel2).overlay(RoundedRectangle(cornerRadius: StudioTheme.panelRadius, style: .continuous).stroke(stroke)))
    }
}

struct InspectorItemHeader: View {
    let icon: String
    let color: Color
    let title: String
    let remove: () -> Void

    var body: some View {
        HStack {
            Image(systemName: icon).foregroundStyle(color)
            Text(title).font(.system(size: 10.5, weight: .bold, design: .monospaced))
            Spacer()
            Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Remove \(title)"))
        }
    }
}

struct EmptyInspectorText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
    }
}

struct ColorField: View {
    let title: String
    @Binding var hex: String
    var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            TextField("#000000", text: $hex)
                .textFieldStyle(.roundedBorder)
                .frame(width: 88)
                .font(.system(size: 10, design: .monospaced))
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingChanged: ((Bool) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.2f", value))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Slider(value: $value, in: range, onEditingChanged: { editing in
                onEditingChanged?(editing)
            })
        }
    }
}

struct StudioButtonStyle: ButtonStyle {
    var prominent = false
    var danger = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 10 : 11, weight: .bold))
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 5 : 8)
            .background(
                Capsule().fill(
                    danger ? red.opacity(configuration.isPressed ? 1 : 0.86) :
                    prominent ? accent.opacity(configuration.isPressed ? 0.82 : 1) :
                    Color.white.opacity(configuration.isPressed ? 0.14 : 0.075)
                )
            )
            .overlay(Capsule().stroke(prominent || danger ? Color.clear : stroke, lineWidth: 1))
            .foregroundStyle(prominent && !danger ? .black : .white)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}
