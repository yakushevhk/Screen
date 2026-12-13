import SwiftUI
import AppKit

@MainActor
final class RecordingControlPanelController {
    static let shared = RecordingControlPanelController()

    private var panel: NSPanel?
    private var hiddenWindows: [NSWindow] = []

    func show(state: StudioState, hideEditor: Bool = true) {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 430, height: 170),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.isMovableByWindowBackground = true
            panel.contentView = NSHostingView(rootView: RecordingControlView(state: state))
            self.panel = panel
        } else {
            panel?.contentView = NSHostingView(rootView: RecordingControlView(state: state))
        }
        let hasNotes = state.settings.speakerNotesShown && !state.settings.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        panel?.setContentSize(NSSize(width: hasNotes ? 430 : 330, height: hasNotes ? 170 : 52))
        positionPanel()
        if hideEditor {
            hideEditorWindows()
        }
        panel?.orderFrontRegardless()
    }

    func hideEditorOnly() {
        hideEditorWindows()
    }

    func hide() {
        panel?.orderOut(nil)
        for window in hiddenWindows {
            window.orderFrontRegardless()
        }
        hiddenWindows = []
    }

    private func hideEditorWindows() {
        guard hiddenWindows.isEmpty else { return }
        for window in NSApplication.shared.windows where window != panel && window.isVisible {
            hiddenWindows.append(window)
            window.orderOut(nil)
        }
    }

    private func positionPanel() {
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 12))
    }
}

struct RecordingControlView: View {
    @ObservedObject var state: StudioState

    var body: some View {
        let notes = state.settings.speakerNotesShown ? state.settings.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let radius: CGFloat = notes.isEmpty ? 25 : 22
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(state.recordingCountdownRemaining > 0 ? Color.yellow : (state.isRecordingPaused ? Color.orange : Color.red))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    if state.recordingCountdownRemaining > 0 {
                        Text("Starting in \(state.recordingCountdownRemaining)")
                            .font(.system(size: 11, weight: .bold))
                    } else {
                        Text(state.isRecordingPaused ? "Paused" : "Recording")
                            .font(.system(size: 11, weight: .bold))
                        if let started = state.recordingStartedAt {
                            Text(started, style: .timer)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 82, alignment: .leading)
                ControlButton(icon: state.isRecordingPaused ? "play.fill" : "pause.fill", help: "Pause/resume", action: state.toggleRecordingPause)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "bookmark.fill", help: "Marker", action: state.addRecordingMarker)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "arrow.clockwise", help: "Restart", action: state.restartRecording)
                    .disabled(state.recordingCountdownRemaining > 0)
                ControlButton(icon: "xmark", help: "Cancel", action: state.cancelRecording)
                    .disabled(state.recordingCountdownRemaining > 0)
                Button(action: state.toggleRecording) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.red))
                }
                .buttonStyle(.plain)
                .help(state.recordingCountdownRemaining > 0 ? "Cancel countdown" : "Stop")
            }
            if !notes.isEmpty {
                TeleprompterText(text: notes, startedAt: state.recordingStartedAt)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(red: 0.07, green: 0.075, blue: 0.09).opacity(0.93)))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
    }
}


private struct TeleprompterText: View {
    let text: String
    let startedAt: Date?

    var body: some View {
        SwiftUI.TimelineView(PeriodicTimelineSchedule(from: .now, by: 1.0 / 24.0)) { context in
            let start = startedAt ?? context.date
            let elapsed = max(0, context.date.timeIntervalSince(start))
            Color.clear
                .overlay(alignment: .topLeading) {
                    Text(text)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineSpacing(5)
                        .frame(width: 350, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: -CGFloat(elapsed * 18))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
        }
        .frame(width: 376, height: 88)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.055)))
    }
}

private struct ControlButton: View {
    let icon: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.09)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
