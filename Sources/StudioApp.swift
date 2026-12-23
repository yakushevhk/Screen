import SwiftUI
import Darwin

final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    private static var openProjectHandler: ((URL) -> Void)?
    private static var pendingProjectURLs: [URL] = []

    static func registerOpenProjectHandler(_ handler: @escaping (URL) -> Void) {
        openProjectHandler = handler
        let pending = pendingProjectURLs
        pendingProjectURLs.removeAll()
        pending.forEach(handler)
    }

    static func openProjects(at urls: [URL]) {
        guard let openProjectHandler else {
            pendingProjectURLs.append(contentsOf: urls)
            return
        }
        urls.forEach(openProjectHandler)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.openProjects(at: urls)
    }
}

@main
struct OpenStudioNativeApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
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
                // 612pt of layout plus the 28pt unified toolbar keeps the whole
                // window resizable down to the intended 980×640 compact size.
                .frame(minWidth: 980, minHeight: 612)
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
            CommandMenu("Preview") {
                // AppKit key equivalents are specified as the unmodified key:
                // Option is represented only in the modifier mask, not by the
                // transformed Option-F character.
                Button("Preview Focus", action: state.togglePreviewFocusMode)
                    .keyboardShortcut("f", modifiers: [.command, .option])
            }
            CommandMenu("Timeline") {
                Button("Play/Pause", action: state.togglePlayback).disabled(!state.canEdit)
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
        }
    }
}
