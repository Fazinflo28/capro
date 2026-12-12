import AppKit
import SwiftUI

@main
struct CaproApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    init() {
        Migration.run()
        AppFonts.register()
        CrashReporter.install()
    }

    var body: some Scene {
        Window("Capro", id: "main") {
            MainView()
                .environmentObject(state)
                .licenseGate()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1440, height: 900)

        WindowGroup("Capro Editor", id: "editor", for: URL.self) { $folder in
            if let folder {
                EditorView(folder: folder)
                    .environmentObject(state)
                    .licenseGate()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1500, height: 940)
        .commands {
            CommandGroup(replacing: .newItem) {
                OpenProjectCommand()
                LibraryCommand()
            }
        }

        Window("Capro Library", id: "library") {
            LibraryView()
                .environmentObject(state)
                .licenseGate()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1240, height: 800)

        Settings {
            SettingsView()
                .environmentObject(state)
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(state)
        } label: {
            MenuBarLabel(state: state)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Keep running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// If you quit while recording, save the recording first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let state = AppState.shared
        guard state.phase != .idle else { return .terminateNow }
        // Recording, starting or still saving ("Saving…" after Stop): finish the files first. Quitting while
        // saving used to cut off the end of long recordings and leave project.json without a duration.
        Task { @MainActor in
            while state.phase == .starting || state.phase == .finishing {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if state.phase == .recording { await state.stopRecording() }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        CameraManager.shared.stop()
    }
}

/// File → Open Project… (⌘O): pick a recording folder and open it in the editor.
struct OpenProjectCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Project…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.directoryURL = ProjectStore.rootFolder
            panel.prompt = "Open"
            panel.message = "Choose a Capro recording folder"
            if panel.runModal() == .OK, let url = panel.url {
                openWindow(id: "editor", value: url)
            }
        }
        .keyboardShortcut("o", modifiers: .command)
    }
}

/// File → Library (⌘L)
struct LibraryCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Library") { openWindow(id: "library") }
            .keyboardShortcut("l", modifiers: .command)
    }
}
