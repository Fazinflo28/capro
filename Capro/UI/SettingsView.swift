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
                Text("If no video frame is written for 30 seconds, or the disk is almost full, the recording stops by itself, saves, and tells you why. If the camera or microphone stops, the screen keeps recording. Recordings stop automatically after 5 hours (pauses don’t count).")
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
                Divider().padding(.vertical, 4)
                GitHubPagesSettings()
            }
        }
    }
}

/// Short links + WhatsApp/iMessage preview cards + transcript, published on your GitHub Pages site.
struct GitHubPagesSettings: View {
    @AppStorage(GitHubPages.repoKey) private var repo = ""
    @State private var token = ""
    @State private var hasToken = GitHubPages.token != nil
    @State private var status: String?
    @State private var ok = false
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Short links with a preview card").font(.system(size: 13, weight: .semibold))
            Text("For every share, Capro adds a small page for that video to your Capro website: a short link like …github.io/capro/v/k3x9pq/, a card with the video's thumbnail in WhatsApp and iMessage, and the transcript under the player.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Repository — default: \(GitHubPages.defaultRepo)", text: $repo)
                .textFieldStyle(.roundedBorder)
            HStack {
                SecureField(hasToken ? "Token saved in Keychain — paste a new one to replace" : "GitHub token (github_pat_…)", text: $token)
                    .textFieldStyle(.roundedBorder)
                Button(checking ? "Checking…" : "Save & Test") { save() }
                    .disabled(checking || (token.isEmpty && !hasToken))
            }
            if let status {
                Label(status, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(ok ? .green : .orange)
            }
            DisclosureGroup("How to make the token (2 minutes, once)") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. Click Create token below (signed in to GitHub as the repository owner).")
                    Text("2. Token name: Capro. Expiration: your choice (No expiration is easiest).")
                    Text("3. Repository access: Only select repositories → \(GitHubPages.repo.split(separator: "/").last.map(String.init) ?? "capro").")
                    Text("4. Permissions → Repository permissions → Contents: Read and write.")
                    Text("5. Generate token, copy it, paste it above and click Save & Test.")
                    Button("Create token on GitHub") {
                        NSWorkspace.shared.open(URL(string: "https://github.com/settings/personal-access-tokens/new")!)
                    }
                    .padding(.top, 4)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.top, 4)
            }
            .font(.caption)
            if hasToken {
                Button("Remove token", role: .destructive) {
                    GitHubPages.setToken(nil); hasToken = false; status = nil
                }
                .font(.caption)
            }
        }
    }

    private func save() {
        if !token.isEmpty { GitHubPages.setToken(token); token = ""; hasToken = true }
        checking = true
        status = nil
        Task { @MainActor in
            do {
                try await GitHubPages.check()
                ok = true
                status = "Connected to \(GitHubPages.repo). Share links now get a preview card and transcript."
            } catch {
                ok = false
                status = error.localizedDescription
            }
            checking = false
        }
    }
}
