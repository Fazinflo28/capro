import Foundation

/// Writes every error to a file. Always to ~/Movies/Capro/app-errors.log,
/// and also to <project folder>/errors.log when a project is involved.
final class ErrorLog {
    static let shared = ErrorLog()
    private let queue = DispatchQueue(label: "Capro.errorlog")
    private let notesLock = NSLock()
    private var notes: [String] = []

    /// Records a step the app took ("Starting screen capture…"). The last 60 steps go into crash reports.
    func note(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        NSLog("Capro step: %@", message)
        notesLock.lock()
        notes.append("[\(stamp)] \(message)")
        if notes.count > 60 { notes.removeFirst(notes.count - 60) }
        notesLock.unlock()
    }

    /// Safe to call while crashing (never waits for the lock).
    func recentNotes() -> String {
        guard notesLock.try() else { return "(busy)" }
        defer { notesLock.unlock() }
        return notes.joined(separator: "\n")
    }

    func log(_ message: String, projectFolder: URL?) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        note("ERROR: " + message)
        NSLog("Capro: %@", message)
        queue.async {
            var targets = [ProjectStore.rootFolder.appendingPathComponent("app-errors.log")]
            // Only into a project folder that still exists: creating it again made an empty "ghost" copy
            // when a recording had been moved or trashed.
            if let folder = projectFolder, FileManager.default.fileExists(atPath: folder.path) {
                targets.append(folder.appendingPathComponent(ProjectStore.errorLogName))
            }
            for url in targets { Self.append(line, to: url) }
        }
    }

    private static func append(_ line: String, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
