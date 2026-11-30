import AppKit
import SwiftUI

/// Capro → Settings… (⌘,)
struct SettingsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("Save recordings to") {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(Theme.violet)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.saveFolder.lastPathComponent).font(.system(size: 13, weight: .medium))
                        Text(state.saveFolder.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
                HStack {
                    Button("Choose…") { state.chooseSaveFolder() }
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: state.saveFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(state.saveFolder)
                    }
                    if !ProjectStore.isUsingDefaultFolder {
                        Button("Use Default (Movies/Capro)") { state.resetSaveFolder() }
                    }
                }
            }

            Section("Recording quality") {
                Picker("Mode", selection: $state.lightRecording) {
                    Text("Best — Retina, 60 fps").tag(false)
                    Text("Lighter — standard size, 30 fps").tag(true)
                }
                .pickerStyle(.radioGroup)
                Text("Choose Lighter for long recordings or if your Mac gets warm. It uses roughly a quarter of the work and much less disk space.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Google Drive (Share links)") {
                GoogleDriveSettingsRow()
            }

            Section("Share page (Loom-style links)") {
                SharePageSettingsRow()
            }

            Section("While recording") {
                Toggle("Hide the Capro window", isOn: $state.hideWindowWhileRecording)
                Toggle("Show the camera bubble on screen", isOn: $state.showBubbleWhileRecording)
                Text("Your camera is always recorded. Turn this off if you see glitches under the bubble when switching windows — the bubble is then hidden while you record, and you still see it in the editor.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("The window, camera bubble and control bar are never captured in your recording.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Keyboard shortcuts (work in any app)") {
                LabeledContent("Start / stop recording", value: "⌘ ⇧ 2")
                LabeledContent("Pause / resume", value: "⌘ ⇧ 1")
            }

            Section("Safety") {
                Text("If no video frame is written for 30 seconds — or the camera or microphone stops — the recording stops by itself, saves, and tells you why. Recordings stop automatically after 3 hours.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(BrandBackground())
        .preferredColorScheme(.dark)
        .frame(width: 560, height: 680)
        .tint(Theme.violet)
    }
}

struct GoogleDriveSettingsRow: View {
    @ObservedObject var account = GoogleDriveAccount.shared
    var body: some View {
        if account.isConnected {
            HStack {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                Text("Connected\(account.email.map { " as \($0)" } ?? "")")
                Spacer()
                Button("Disconnect") { account.disconnect() }
            }
        } else {
            DriveSetupView(account: account)
        }
    }
}


/// Capro share page (Loom-style links). Uses the public Capro page unless you host your own.
struct SharePageSettingsRow: View {
    @AppStorage(DriveUploader.useSharePageKey) private var usePage = true
    @AppStorage(DriveUploader.sharePageKey) private var address = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Share links open a Capro page (like Loom)", isOn: $usePage)
            Text(usePage
                 ? "People see your video on a Capro page with a player, Copy link and Download. The video itself stays in your Google Drive."
                 : "Share links open Google Drive directly.")
                .font(.caption).foregroundStyle(.secondary)
            if usePage {
                TextField("Own page address (optional) — default: \(DriveUploader.defaultSharePage)", text: $address)
                    .textFieldStyle(.roundedBorder)
                Button("Test the page") {
                    if let url = URL(string: DriveUploader.shareLink(for: "CaproTestVideo123", title: "Test video", date: Date())) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}
