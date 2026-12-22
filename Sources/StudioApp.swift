import SwiftUI
import Darwin

/// Principal application object used to give the editor's text-field-safe
/// hotkey layer first chance at keyDown events. macOS evaluates menu key
/// equivalents inside NSApplication.sendEvent, before local event monitors;
/// unhandled events continue through super and therefore through normal menus.
@objc(OpenStudioApplication)
final class OpenStudioApplication: NSApplication {
    @MainActor static weak var hotkeyState: StudioState?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let handled = MainActor.assumeIsolated {
                Self.hotkeyState?.consumeApplicationKeyDown(event) ?? false
            }
            if handled { return }
        }
        super.sendEvent(event)
    }
}

@main
struct OpenStudioNativeApp: App {
    @StateObject private var state = StudioState()

    init() {
        if CommandLine.arguments.contains("--mcp") {
            MCPServer.run()
            Darwin.exit(0)
        }
    }

    var body: some Scene {
        WindowGroup("OpenStudio Native") {
            StudioRootView()
                .environmentObject(state)
                .frame(minWidth: 980, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
        .commands {
            // Shifted letter key-equivalents must use the uppercase character:
            // macOS menu matching compares against the shifted event character.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo", action: state.undo).keyboardShortcut("z", modifiers: [.command]).disabled(!state.canUndo)
                Button("Redo", action: state.redo).keyboardShortcut("Z", modifiers: [.command, .shift]).disabled(!state.canRedo)
            }
            CommandGroup(after: .newItem) {
                Button("Import Media…", action: state.importMedia).keyboardShortcut("i", modifiers: [.command])
                Button("Open Project…", action: state.openProject).keyboardShortcut("o", modifiers: [.command])
                Button("Save Project", action: state.saveProject).keyboardShortcut("s", modifiers: [.command]).disabled(!state.canEdit)
                Button("Save Project As…", action: state.saveProjectAs).keyboardShortcut("S", modifiers: [.command, .shift]).disabled(!state.canEdit)
                Divider()
                Button("Export…", action: state.export).keyboardShortcut("e", modifiers: [.command]).disabled(!state.canEdit)
            }
            CommandMenu("Timeline") {
                Button("Play/Pause", action: state.togglePlayback).keyboardShortcut(.space, modifiers: []).disabled(!state.canEdit)
                Button("Split at Playhead", action: state.splitClipAtPlayhead).keyboardShortcut("b", modifiers: [.command]).disabled(!state.canEdit)
                Button("Duplicate Selected Clip") {
                    if let selectedClipID = state.selectedClipID {
                        state.duplicateClip(selectedClipID)
                    }
                }
                .keyboardShortcut("d", modifiers: [.command])
                .disabled(!state.canEdit || state.selectedClipID == nil)
                Button("Add Zoom at Playhead", action: state.addZoom).disabled(!state.canEdit)
                Divider()
                Button("Move Selected Clip Left") { state.moveSelectedClip(by: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(!state.canMoveSelectedClip(by: -1))
                Button("Move Selected Clip Right") { state.moveSelectedClip(by: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(!state.canMoveSelectedClip(by: 1))
                Button("Heal Selected Clip with Next", action: state.mergeSelectedWithNext).disabled(!state.canEdit)
                Divider()
                Button("Zoom Timeline In") { state.adjustTimelineMagnification(multiplying: 1.35) }.keyboardShortcut("+", modifiers: [.command]).disabled(!state.canEdit)
                Button("Zoom Timeline Out") { state.adjustTimelineMagnification(multiplying: 1 / 1.35) }.keyboardShortcut("-", modifiers: [.command]).disabled(!state.canEdit)
            }
            CommandGroup(after: .sidebar) {
                // Keep the menu identity stable. A state-dependent title causes
                // the command to be rebuilt after every toggle, which can drop
                // key-equivalent dispatch on macOS; a checked Toggle preserves
                // both state presentation and the stable shortcut.
                Toggle("Preview Focus", isOn: Binding(
                    get: { state.previewFocusMode },
                    set: { state.previewFocusMode = $0 }
                ))
                .keyboardShortcut("F", modifiers: [.command, .shift])
            }
        }
    }
}
