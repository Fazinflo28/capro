import Darwin
import Foundation

/// If Capro ever crashes, this writes the reason, where it happened, and the last steps the app took
/// to <save folder>/last-crash.log. Next launch, the app shows a message with a button to open it.
enum CrashReporter {
    static var logURL: URL { ProjectStore.rootFolder.appendingPathComponent("last-crash.log") }
    private static let seenKey = "crash.lastSeenDate"

    static func install() {
        try? FileManager.default.createDirectory(at: ProjectStore.rootFolder, withIntermediateDirectories: true)

        // Objective-C exceptions (most AVFoundation / AppKit misuse ends up here)
        NSSetUncaughtExceptionHandler { exception in
            let text = """
            Capro crashed — Objective-C exception
            Time: \(Date())
            Name: \(exception.name.rawValue)
            Reason: \(exception.reason ?? "unknown")

            Where:
            \(exception.callStackSymbols.prefix(45).joined(separator: "\n"))

            Last steps:
            \(ErrorLog.shared.recentNotes())
            """
            try? text.write(to: CrashReporter.logURL, atomically: true, encoding: .utf8)
        }

        // Swift runtime errors and memory errors arrive as signals
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            signal(sig) { s in
                let text = """
                Capro crashed — signal \(s)
                Time: \(Date())

                Where:
                \(Thread.callStackSymbols.prefix(45).joined(separator: "\n"))

                Last steps:
                \(ErrorLog.shared.recentNotes())
                """
                try? text.write(to: CrashReporter.logURL, atomically: true, encoding: .utf8)
                signal(s, SIG_DFL)
                raise(s)
            }
        }
    }

    /// A crash report newer than the last one we showed, if any.
    static func newReport() -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let date = attrs[.modificationDate] as? Date else { return nil }
        let seen = UserDefaults.standard.double(forKey: seenKey)
        return date.timeIntervalSince1970 > seen + 0.5 ? logURL : nil
    }

    /// "29 Nov at 10:00 PM" — when the report was written.
    static func reportDateText(_ url: URL) -> String {
        guard let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else {
            return "an earlier run"
        }
        let f = DateFormatter()
        f.dateFormat = "d MMM 'at' h:mm a"
        return f.string(from: date)
    }

    static func markSeen() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: seenKey)
    }
}
