import SwiftUI
import Darwin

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
                .frame(minWidth: 1160, minHeight: 720)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Undo", action: state.undo).keyboardShortcut("z", modifiers: [.command]).disabled(!state.canUndo)
                Button("Redo", action: state.redo).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!state.canRedo)
            }
            CommandGroup(after: .newItem) {
                Button("Import Media…", action: state.importMedia).keyboardShortcut("i", modifiers: [.command])
                Button("Open Project…", action: state.openProject).keyboardShortcut("o", modifiers: [.command])
                Button("Save Project", action: state.saveProject).keyboardShortcut("s", modifiers: [.command]).disabled(!state.canEdit)
                Button("Save Project As…", action: state.saveProjectAs).keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!state.canEdit)
                Divider()
                Button("Play/Pause", action: state.togglePlayback).keyboardShortcut(.space, modifiers: []).disabled(!state.canEdit)
                Button("Split at Playhead", action: state.splitClipAtPlayhead).keyboardShortcut("b", modifiers: [.command]).disabled(!state.canEdit)
                Button("Zoom Timeline In") { state.adjustTimelineMagnification(multiplying: 1.35) }.keyboardShortcut("+", modifiers: [.command]).disabled(!state.canEdit)
                Button("Zoom Timeline Out") { state.adjustTimelineMagnification(multiplying: 1 / 1.35) }.keyboardShortcut("-", modifiers: [.command]).disabled(!state.canEdit)
                Button("Export…", action: state.export).keyboardShortcut("e", modifiers: [.command]).disabled(!state.canEdit)
            }
        }
    }
}
