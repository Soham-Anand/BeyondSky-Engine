/// The editor application: its window and its menus.

import AppKit
import BeyondSky
import SwiftUI

final class EditorAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var state: EditorState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        return state.confirmDiscardChanges() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct EditorApp: App {
    @NSApplicationDelegateAdaptor(EditorAppDelegate.self) private var delegate
    @State private var state = EditorState()

    var body: some Scene {
        Window("BeyondSky Editor", id: "main") {
            RootView()
                .environment(state)
                .frame(minWidth: 1100, minHeight: 700)
                .onAppear {
                    delegate.state = state
                    // `--open <folder>` opens a project straight away.
                    let arguments = CommandLine.arguments
                    if let index = arguments.firstIndex(of: "--open"), index + 1 < arguments.count {
                        state.openProject(at: URL(fileURLWithPath: arguments[index + 1]))
                    }
                }
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands { EditorCommands(state: state) }

        Window("Mesh Animator", id: "animator") {
            AnimatorWindowView()
                .environment(state)
        }
        .defaultSize(width: 1080, height: 720)
    }
}

struct EditorCommands: Commands {
    let state: EditorState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { state.showNewProjectSheet = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open Project…") { state.chooseAndOpenProject() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("New Map…") { state.newMap() }
                .keyboardShortcut("n")
                .disabled(state.project == nil)
            Menu("Open Map") {
                ForEach(state.project?.maps() ?? [], id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { state.openMap(at: url) }
                }
            }
            .disabled(state.project == nil)
            Divider()
            Button("Close Project") { state.closeProject() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(state.project == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Map") { state.saveMap() }
                .keyboardShortcut("s")
                .disabled(state.mapURL == nil)
            Button("Save Map As…") { state.saveMapAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(state.mapURL == nil)
            Button("Revert to Saved") { state.revertMap() }
                .disabled(!state.isDirty)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(state.session.undoName.map { "Undo \($0)" } ?? "Undo") { state.undo() }
                .keyboardShortcut("z")
                .disabled(!state.canUndo)
            Button(state.session.redoName.map { "Redo \($0)" } ?? "Redo") { state.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!state.canRedo)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Duplicate") { state.duplicateSelection() }
                .keyboardShortcut("d")
                .disabled(state.selection.isEmpty)
            Button("Delete Selection") { state.deleteSelection() }
                .disabled(state.selection.isEmpty)
            Button("Deselect All") { state.select(nil) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        CommandMenu("Play") {
            Button(state.isTestDriving ? "Stop Test Drive" : "Test Drive") { state.toggleTestDrive() }
                .keyboardShortcut("p", modifiers: .option)
                .disabled(state.project == nil)
            Toggle("Start at Camera", isOn: Binding(get: { state.spawnAtCamera }, set: { state.spawnAtCamera = $0 }))
        }
        CommandMenu("Project") {
            Button("Open in Xcode") { state.openInXcode() }
                .keyboardShortcut("x", modifiers: [.command, .option])
                .disabled(state.project == nil)
            Button("Mesh Animator…") { state.openInAnimator(state.carAsset) }
                .keyboardShortcut("a", modifiers: [.command, .option])
            Button("Import Model…") { state.importModel() }
                .disabled(state.project == nil)
            Divider()
            Button("Update Engine…") { state.updateEngine() }
                .disabled(state.project == nil)
            Button("Check Map") { state.validate() }
                .disabled(state.project == nil)
        }
    }
}

/// Shows the project browser until a project is open, then the editor.
struct RootView: View {
    @Environment(EditorState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if state.project == nil {
                ProjectBrowserView()
            } else {
                EditorWindowView()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAnimatorWindow)) { _ in
            openWindow(id: "animator")
        }
        .sheet(isPresented: Binding(get: { state.showNewProjectSheet }, set: { state.showNewProjectSheet = $0 })) {
            NewProjectSheet()
                .environment(state)
        }
    }
}
