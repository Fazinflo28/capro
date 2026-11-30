import Foundation

/// App version: YY.NN — the year (2026 → 26) and the release number that year. Set in the project (MARKETING_VERSION).
enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "26.01" }
    /// e.g. "Capro 26.01"
    static var nameAndVersion: String { "Capro \(version)" }
}
