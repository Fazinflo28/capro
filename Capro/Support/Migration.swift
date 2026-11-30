import Foundation

/// ProRecord was renamed to Capro. macOS sees Capro as a new app, so on the first launch we bring over
/// your settings, presets, save folder and Google Drive login from ProRecord. Runs once; changes nothing in ProRecord.
enum Migration {
    private static let doneKey = "migratedFromProRecord"
    static let oldBundleID = "com.personal.ProRecord"
    static let oldKeychainService = "ProRecord.GoogleDrive"

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)

        // 1. Settings + presets (only ProRecord's own keys)
        if let old = defaults.persistentDomain(forName: oldBundleID) {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            ErrorLog.shared.note("Brought over \(old.count) settings from ProRecord")
        }

        // 2. Recordings: keep using ~/Movies/ProRecord if that is where your recordings are.
        if (defaults.string(forKey: ProjectStore.saveFolderKey) ?? "").isEmpty {
            let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
            let oldFolder = movies.appendingPathComponent("ProRecord", isDirectory: true)
            let newFolder = movies.appendingPathComponent("Capro", isDirectory: true)
            if FileManager.default.fileExists(atPath: oldFolder.path) && !FileManager.default.fileExists(atPath: newFolder.path) {
                defaults.set(oldFolder.path, forKey: ProjectStore.saveFolderKey)
            }
        }
    }
}
