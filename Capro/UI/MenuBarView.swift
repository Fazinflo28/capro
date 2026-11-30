import AppKit
import SwiftUI

/// The icon in the menu bar. Shows the timer while recording.
struct MenuBarLabel: View {
    @ObservedObject var state: AppState

    var body: some View {
        switch state.phase {
        case .recording:
            Text(state.isPaused ? "❚❚ \(state.elapsedText)" : "● REC \(state.elapsedText)")
        case .finishing:
            Text("Saving…")
        default:
            Image(systemName: "record.circle")
        }
    }
}

/// The menu that opens when you click the menu bar icon.
struct MenuBarContent: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        switch state.phase {
        case .recording:
            Text(state.isPaused ? "Paused — \(state.elapsedText)" : "Recording — \(state.elapsedText)")
            Button(state.isPaused ? "Resume   ⌘⇧1" : "Pause   ⌘⇧1") { state.togglePause() }
            Button("Stop Recording   ⌘⇧2") { Task { await state.stopRecording() } }
        case .starting:
            Text("Starting…")
        case .finishing:
            Text("Saving the recording…")
        case .idle:
            Button("Start Recording   ⌘⇧2") { Task { await state.startRecording() } }
        }

        Divider()

        Button("Show Capro") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Library") {
            openWindow(id: "library")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Open Recordings Folder") {
            try? FileManager.default.createDirectory(at: ProjectStore.rootFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(ProjectStore.rootFolder)
        }
        SettingsLink { Text("Settings…") }

        Divider()

        Button("Quit Capro") { NSApp.terminate(nil) }
    }
}
