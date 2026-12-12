import Foundation

/// Recordings that must not be renamed, moved or trashed right now: the one being recorded and the ones open
/// in an editor. Moving them used to split a recording in two (the video in the moved folder, project.json and
/// the cursor data written to an empty copy at the old path).
enum BusyFolders {
    private static let lock = NSLock()
    private static var counts: [String: Int] = [:]

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    static func add(_ url: URL) {
        lock.lock(); counts[key(url), default: 0] += 1; lock.unlock()
    }

    static func remove(_ url: URL) {
        lock.lock()
        let k = key(url)
        if let n = counts[k], n > 1 { counts[k] = n - 1 } else { counts[k] = nil }
        lock.unlock()
    }

    /// True if `url` is busy, or (for a Library folder) contains a busy recording.
    static func isBusy(_ url: URL) -> Bool {
        let k = key(url)
        lock.lock(); defer { lock.unlock() }
        return counts.keys.contains { $0 == k || $0.hasPrefix(k + "/") }
    }
}
