import AppKit
import Foundation

/// Share button: export → upload to Google Drive → make the link → copy it. Cancel works at every step.
@MainActor
final class ShareJob: ObservableObject {
    enum Phase: Equatable {
        case idle, exporting, uploading, linking
        case done(String)
        case failed(String)
        case cancelled
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0

    private let exportJob = ExportJob()
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .exporting, .uploading, .linking: return true
        default: return false
        }
    }

    var statusText: String {
        switch phase {
        case .idle: return ""
        case .exporting: return "Making the video… \(Int(progress * 100))%"
        case .uploading: return "Uploading to Google Drive… \(Int(progress * 100))%"
        case .linking: return "Creating the link…"
        case .done: return "Link copied to your clipboard ✓"
        case .failed(let message): return message
        case .cancelled: return "Cancelled."
        }
    }

    func reset() { if !isRunning { phase = .idle; progress = 0 } }

    func start(model: EditorModel, makePublic: Bool) {
        guard !isRunning else { return }
        progress = 0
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
                let link = DriveUploader.shareLink(for: fileID, title: model.folder.lastPathComponent, date: Date())
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
                model.addShare(ShareRecord(fileID: fileID, permissionID: permissionID, link: link, date: Date(),
                                           fileName: file.lastPathComponent, isPublic: makePublic))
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

    func cancel() {
        task?.cancel()
        exportJob.cancel()
    }
}
