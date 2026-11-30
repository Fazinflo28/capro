import Foundation

/// Where projects live and how their files are read and written.
enum ProjectStore {
    static let rawVideoName = "raw.mov"
    static let cameraVideoName = "camera.mov"
    static let eventsName = "events.json"
    static let projectName = "project.json"
    static let errorLogName = "errors.log"

    static let saveFolderKey = "saveFolderPath"

    /// ~/Movies/Capro
    static var defaultRootFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("Capro", isDirectory: true)
    }

    /// The folder chosen in Settings, or ~/Movies/Capro.
    static var rootFolder: URL {
        if let path = UserDefaults.standard.string(forKey: saveFolderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultRootFolder
    }

    static func setRootFolder(_ url: URL?) {
        UserDefaults.standard.set(url?.path, forKey: saveFolderKey)
    }

    static var isUsingDefaultFolder: Bool {
        (UserDefaults.standard.string(forKey: saveFolderKey) ?? "").isEmpty
    }

    /// Makes e.g. <save folder>/Recording 2026-11-29 at 14.03.22/
    static func makeNewProjectFolder() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let baseName = "Recording \(formatter.string(from: Date()))"

        try FileManager.default.createDirectory(at: rootFolder, withIntermediateDirectories: true)
        var url = rootFolder.appendingPathComponent(baseName, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = rootFolder.appendingPathComponent("\(baseName) (\(n))", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: url))
    }
}
