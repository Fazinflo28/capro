@preconcurrency import AVFoundation
import Foundation

/// Exports the edited video to MP4 (H.264) with progress, Cancel, and a 30-second "stuck" check.
@MainActor
final class ExportJob: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        case finished(URL)
        case failed(String)
        case cancelled
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0

    private var session: AVAssetExportSession?
    private var timer: Timer?
    private var lastProgress: Float = -1
    private var lastChange = Date()
    private var outputURL: URL?
    private var folder: URL?
    static let stallTimeout: TimeInterval = 30
    private var stallLimit: TimeInterval = 30

    var isRunning: Bool { phase == .running }

    func start(model: EditorModel) {
        guard !isRunning else { return }
        guard let asset = model.exportAsset else {
            fail("The video is not ready yet. Wait a moment and try again.", folder: model.folder)
            return
        }
        let s = model.settings
        let size = model.outputSize(shortSide: s.exportResolution.shortSide)
        let videoComposition = model.makeVideoComposition(renderSize: size, fps: s.exportFPS)

        let exports = model.folder.appendingPathComponent("Exports", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        } catch {
            fail("Could not create the Exports folder: \(error.localizedDescription)", folder: model.folder)
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = exports.appendingPathComponent("Capro \(formatter.string(from: Date())) \(s.exportResolution.label).mp4")

        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            fail("This Mac could not create an export session.", folder: model.folder)
            return
        }
        let mix = model.makeAudioMix()
        if let problem = ObjCExceptionCatcher.catching({
            session.outputURL = url
            session.outputFileType = .mp4
            session.videoComposition = videoComposition
            session.audioMix = mix
            // Off: "optimize for network" rewrites the whole finished MP4 at the end. For a long export that took
            // minutes with no progress, the stall check below cancelled it and deleted the finished file.
            session.shouldOptimizeForNetworkUse = false
        }) {
            fail("Export could not be set up: \(problem)", folder: model.folder)
            return
        }
        ErrorLog.shared.note("Export started: \(Int(size.width))×\(Int(size.height)) \(s.exportFPS) fps")
        // 4K frames take much longer each; a busy Mac can pause progress for a while without being stuck.
        stallLimit = size.width * size.height > 4_000_000 ? 120 : 60

        self.session = session
        self.outputURL = url
        self.folder = model.folder
        progress = 0
        lastProgress = -1
        lastChange = Date()
        phase = .running

        if let problem = ObjCExceptionCatcher.catching({
            session.exportAsynchronously { @Sendable [weak self] in
                Task { @MainActor in self?.sessionFinished() }
            }
        }) {
            fail("Export could not start: \(problem)", folder: model.folder)
            cleanUp(deleteFile: true)
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func cancel() {
        guard isRunning else { return }
        phase = .cancelled
        session?.cancelExport()
        cleanUp(deleteFile: true)
    }

    func reset() {
        if !isRunning { phase = .idle; progress = 0 }
    }

    private func tick() {
        guard isRunning, let session else { return }
        let p = session.progress
        if p != lastProgress {
            lastProgress = p
            lastChange = Date()
            progress = Double(p)
        } else if p < 0.99, Date().timeIntervalSince(lastChange) > stallLimit {
            // (At 99–100 % the file is being closed: never cancel then, it would delete a finished export.)
            session.cancelExport()
            fail("Export stopped: no progress for \(Int(stallLimit)) seconds. Try 1080p, or close other heavy apps and try again.", folder: folder)
            cleanUp(deleteFile: true)
        }
    }

    private func sessionFinished() {
        guard let session else { return }
        switch session.status {
        case .completed:
            progress = 1
            if let outputURL { phase = .finished(outputURL) }
            cleanUp(deleteFile: false)
        case .cancelled:
            if case .failed = phase {} else { phase = .cancelled }
            cleanUp(deleteFile: true)
        case .failed:
            fail("Export failed: \(Self.describe(session.error))", folder: folder)
            cleanUp(deleteFile: true)
        default:
            break
        }
    }

    /// "Operation Stopped" alone says nothing — add AVFoundation's reason and the underlying error.
    static func describe(_ error: Error?) -> String {
        guard let error else { return "unknown error" }
        let ns = error as NSError
        var parts = [ns.localizedDescription]
        if let reason = ns.localizedFailureReason, !reason.isEmpty, reason != ns.localizedDescription { parts.append(reason) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("(\(underlying.domain) \(underlying.code): \(underlying.localizedDescription))")
        }
        parts.append("[\(ns.domain) \(ns.code)]")
        return parts.joined(separator: " ")
    }

    private func fail(_ message: String, folder: URL?) {
        ErrorLog.shared.log(message, projectFolder: folder)
        phase = .failed(message)
    }

    private func cleanUp(deleteFile: Bool) {
        timer?.invalidate()
        timer = nil
        if deleteFile, let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        session = nil
    }
}
