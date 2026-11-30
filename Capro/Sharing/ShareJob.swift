import AppKit
import Foundation

/// Share button: export → upload to Google Drive → make the link → copy it. Cancel works at every step.
@MainActor
final class ShareJob: ObservableObject {
    enum Phase: Equatable {
        case idle, exporting, uploading, linking, publishing
        case done(String)
        case failed(String)
        case cancelled
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0
    /// Shown with a finished link when the share page could not be made (the plain link still works).
    @Published private(set) var warning: String?

    private let exportJob = ExportJob()
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .exporting, .uploading, .linking, .publishing: return true
        default: return false
        }
    }

    var statusText: String {
        switch phase {
        case .idle: return ""
        case .exporting: return "Making the video… \(Int(progress * 100))%"
        case .uploading: return "Uploading to Google Drive… \(Int(progress * 100))%"
        case .linking: return "Creating the link…"
        case .publishing: return "Publishing your share page with preview card… (about a minute)"
        case .done: return "Link copied to your clipboard ✓"
        case .failed(let message): return message
        case .cancelled: return "Cancelled."
        }
    }

    func reset() { if !isRunning { phase = .idle; progress = 0; warning = nil } }

    func start(model: EditorModel, makePublic: Bool) {
        guard !isRunning else { return }
        progress = 0
        warning = nil
        phase = .exporting
        task = Task { @MainActor in
            do {
                let account = GoogleDriveAccount.shared
                guard account.isConnected else { throw DriveError.notConnected }

                // 1. Export (reuses the normal export, with its own 30-second stuck check)
                ErrorLog.shared.note("Share: exporting")
                exportJob.reset()
                exportJob.start(model: model)
                while exportJob.isRunning {
                    progress = exportJob.progress * 0.4
                    try await Task.sleep(nanoseconds: 200_000_000)
                    try Task.checkCancellation()
                }
                let file: URL
                switch exportJob.phase {
                case .finished(let url): file = url
                case .failed(let message): throw DriveError.badResponse(message)
                default: throw CancellationError()
                }

                // 2. Upload
                phase = .uploading
                ErrorLog.shared.note("Share: uploading \(file.lastPathComponent)")
                let token: DriveUploader.TokenProvider = { try await account.validAccessToken() }
                let folder = try await DriveUploader.ensureFolder(token: token)
                let fileID = try await DriveUploader.upload(file: file, name: file.lastPathComponent,
                                                            folderID: folder, token: token) { value in
                    Task { @MainActor in self.progress = 0.4 + value * 0.55 }
                }

                // 3. Link
                phase = .linking
                var permissionID: String?
                if makePublic { permissionID = try await DriveUploader.makePublic(fileID: fileID, token: token) }
                let title = model.folder.lastPathComponent
                var link = DriveUploader.shareLink(for: fileID, title: title, date: Date())
                var pageCode: String?

                // 4. Short link + preview card + transcript: a page for this video on the Capro GitHub Pages site
                if makePublic && GitHubPages.isConfigured {
                    phase = .publishing
                    progress = 0.96
                    do {
                        let code = GitHubPages.newCode()
                        let thumb = await GitHubPages.thumbnail(from: file)
                        let data = Self.pageData(model: model, fileID: fileID, title: title)
                        let length = Self.clock(model.trimmedDuration)
                        let html = try await GitHubPages.makePage(code: code, data: data, title: title,
                                                                  description: "Screen recording · \(length) · Watch on Capro")
                        try await GitHubPages.publish(code: code, html: html, thumbnail: thumb)
                        if let url = GitHubPages.pageURL(code: code) {
                            link = url.absoluteString
                            pageCode = code
                            ErrorLog.shared.note("Share: page published, waiting for GitHub Pages")
                            if !(await GitHubPages.waitUntilLive(url, timeout: 120)) {
                                warning = "The page is still being published by GitHub — the link starts working within a minute or two."
                            }
                        }
                    } catch {
                        warning = "Could not make the share page (\(error.localizedDescription)). This link works, but without a preview card or transcript."
                        ErrorLog.shared.log("Share page failed: \(error.localizedDescription)", projectFolder: model.folder)
                    }
                }

                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
                model.addShare(ShareRecord(fileID: fileID, permissionID: permissionID, link: link, date: Date(),
                                           fileName: file.lastPathComponent, isPublic: makePublic, pageCode: pageCode))
                progress = 1
                phase = .done(link)
                ErrorLog.shared.note("Share: link ready")
                NotificationCenter.default.post(name: .caproLibraryChanged, object: nil)
            } catch is CancellationError {
                exportJob.cancel()
                phase = .cancelled
            } catch {
                exportJob.cancel()
                if Task.isCancelled { phase = .cancelled; return }
                let message = error.localizedDescription
                ErrorLog.shared.log("Share failed: \(message)", projectFolder: model.folder)
                phase = .failed(message)
            }
        }
    }

    /// Everything the share page shows: video id, title, date, length and the transcript (edited timing).
    private static func pageData(model: EditorModel, fileID: String, title: String) -> [String: Any] {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        var data: [String: Any] = [
            "v": fileID, "title": title, "date": formatter.string(from: Date()),
            "duration": (model.trimmedDuration * 10).rounded() / 10,
        ]
        if let words = model.transcript?.words, !words.isEmpty {
            var lines: [[String: Any]] = []
            var current: [String] = []
            var start = 0.0, last = 0.0
            for w in words where !model.isRemoved(w) {
                let t = model.compTime(forSource: w.start)
                if current.isEmpty { start = t }
                else if t - last > 1.4 || current.count >= 16 {
                    lines.append(["t": (start * 10).rounded() / 10, "text": current.joined(separator: " ")])
                    current = []; start = t
                }
                current.append(w.text)
                last = model.compTime(forSource: w.end)
                if let end = w.text.last, ".?!".contains(end), current.count >= 5 {
                    lines.append(["t": (start * 10).rounded() / 10, "text": current.joined(separator: " ")])
                    current = []
                }
            }
            if !current.isEmpty { lines.append(["t": (start * 10).rounded() / 10, "text": current.joined(separator: " ")]) }
            data["transcript"] = lines
        }
        return data
    }

    private static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    func cancel() {
        task?.cancel()
        exportJob.cancel()
    }
}
