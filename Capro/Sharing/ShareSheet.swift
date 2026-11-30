import AppKit
import SwiftUI

/// The Share window (from the editor): connect Google Drive once, then one click → link copied.
struct ShareSheet: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var job: ShareJob
    @ObservedObject var account = GoogleDriveAccount.shared
    @Binding var isPresented: Bool
    @State private var makePublic = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                IconBadge(systemName: "link", size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share link").font(.system(size: 17, weight: .bold))
                    Text("Uploads to your Google Drive and copies a link anyone can watch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { isPresented = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .disabled(job.isRunning)
            }

            if !account.isConnected {
                DriveSetupView(account: account)
            } else {
                connectedContent
            }

            if !model.shares.isEmpty {
                Divider().opacity(0.4)
                Text("Links for this recording").font(.system(size: 12, weight: .semibold))
                ForEach(model.shares.reversed()) { record in
                    ShareRecordRow(record: record, model: model)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(Theme.ink)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(job.isRunning)
        .tint(Theme.accent)
    }

    @ViewBuilder
    private var connectedContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            Text("Google Drive: \(account.email ?? "connected")").font(.system(size: 12))
            Spacer()
            Button("Disconnect") { account.disconnect() }
                .buttonStyle(.borderless).font(.system(size: 11))
                .disabled(job.isRunning)
        }

        switch job.phase {
        case .idle, .failed, .cancelled:
            VStack(alignment: .leading, spacing: 10) {
                Row("Who can watch", icon: makePublic ? "globe" : "lock.fill") {
                    Picker("", selection: $makePublic) {
                        Text("Anyone with the link").tag(true)
                        Text("Only me").tag(false)
                    }
                    .labelsHidden().frame(width: 200)
                }
                Row("Quality", icon: "rectangle.on.rectangle") {
                    Picker("", selection: $model.state.settings.exportResolution) {
                        ForEach(ExportResolution.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                }
                if makePublic {
                    Label("Anyone who has the link can watch (and forward) it. Check nothing private is on screen.",
                          systemImage: "exclamationmark.shield")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if case .failed(let message) = job.phase {
                    MessageBanner(text: message, isError: true) { job.reset() }
                }
                if job.phase == .cancelled {
                    Text("Cancelled.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button {
                        job.start(model: model, makePublic: makePublic)
                    } label: {
                        Label("Create Share Link", systemImage: "link.badge.plus")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                    .keyboardShortcut(.defaultAction)
                }
            }
        case .exporting, .uploading, .linking, .publishing:
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: job.progress).tint(Theme.accent)
                HStack {
                    Text(job.statusText).font(.system(size: 12, design: .monospaced))
                    Spacer()
                    Button("Cancel", role: .cancel) { job.cancel() }
                }
                Text("Big videos take a while to upload. If nothing moves for 30 seconds it retries, and tells you if it can't continue.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .done(let link):
            VStack(alignment: .leading, spacing: 10) {
                Label("Link copied to your clipboard", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Theme.accent).font(.system(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    Text(link)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                    Button { copy(link) } label: { Image(systemName: "doc.on.doc") }.help("Copy again")
                    Button { NSWorkspace.shared.open(URL(string: link)!) } label: { Image(systemName: "safari") }.help("Open")
                }
                Text("Google Drive may need a few minutes to process a new video before it plays smoothly.")
                    .font(.caption).foregroundStyle(.secondary)
                if let warning = job.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange)
                } else if !GitHubPages.isConfigured && DriveUploader.usesSharePage {
                    Label("Want a short link with a preview card and transcript? Add your GitHub token in Settings (⌘,) → Share page.",
                          systemImage: "sparkles").font(.system(size: 11)).foregroundStyle(Theme.lilac)
                }
                if !DriveUploader.usesSharePage {
                    Label("Want a Capro page instead of a Drive link (like Loom)? Turn it on in Settings (⌘,) → Share page.",
                          systemImage: "sparkles")
                        .font(.system(size: 11)).foregroundStyle(Theme.lilac)
                }
                HStack {
                    Button("Share again") { job.reset() }
                    Spacer()
                    Button("Done") { isPresented = false }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func copy(_ link: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }
}

/// One-time Google Drive setup (also shown in Settings).
struct DriveSetupView: View {
    @ObservedObject var account: GoogleDriveAccount
    @State private var showSteps = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !account.isSetUp {
                DisclosureGroup("One-time setup (about 10 minutes)", isExpanded: $showSteps) {
                    VStack(alignment: .leading, spacing: 7) {
                        step(1, "Open Google Cloud Console and create a project called “Capro”.")
                        step(2, "APIs & Services → Library → search “Google Drive API” → Enable.")
                        step(3, "Google Auth Platform → Branding: app name Capro, your email → Save. Audience: External, then Publish app (so you stay signed in).")
                        step(4, "Clients → Create client → Application type: Desktop app → Create.")
                        step(5, "Copy the Client ID and Client secret into the boxes below, then click Connect.")
                        Button {
                            NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/library/drive.googleapis.com")!)
                        } label: { Label("Open Google Cloud Console", systemImage: "arrow.up.right.square") }
                        .controlSize(.small)
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))
            }
            TextField("Client ID (ends with .apps.googleusercontent.com)", text: $account.clientID)
                .textFieldStyle(.roundedBorder)
            SecureField("Client secret", text: $account.clientSecret)
                .textFieldStyle(.roundedBorder)
            if let error = account.errorMessage {
                MessageBanner(text: error, isError: true) { account.errorMessage = nil }
            }
            HStack {
                Text("Capro can only see the videos it uploads — nothing else in your Drive.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await account.connect() }
                } label: {
                    HStack(spacing: 6) {
                        if account.isConnecting { ProgressView().controlSize(.small) }
                        Text(account.isConnecting ? "Waiting for browser…" : "Connect Google Drive")
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(!account.isSetUp || account.isConnecting)
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                .frame(width: 18, height: 18).background(Theme.accentSoft, in: Circle())
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A link made earlier: copy, open, or stop sharing.
struct ShareRecordRow: View {
    let record: ShareRecord
    @ObservedObject var model: EditorModel
    @State private var working = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: record.isPublic ? "globe" : "lock.fill")
                .foregroundStyle(record.isPublic ? Theme.accent : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.fileName).font(.system(size: 11.5)).lineLimit(1)
                Text(record.isPublic ? "Anyone with the link" : "Private").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(record.link, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .help("Copy link")
            Button { NSWorkspace.shared.open(URL(string: record.link)!) } label: { Image(systemName: "safari") }
                .help("Open in browser")
            if record.isPublic && record.permissionID != nil {
                Button {
                    working = true
                    Task { await model.stopSharing(record); working = false }
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("Stop sharing") }
                }
                .font(.system(size: 11))
                .help("Turn the public link off (the video stays private in your Drive)")
            }
        }
        .buttonStyle(.borderless)
        .padding(8)
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }
}
