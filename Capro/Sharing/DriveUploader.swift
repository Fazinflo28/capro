import Foundation

/// Talks to the Google Drive API: makes a "Capro" folder, uploads videos in resumable chunks
/// (survives Wi-Fi hiccups), and turns on "anyone with the link can view".
enum DriveUploader {
    static let chunkSize = 8 * 1024 * 1024            // 8 MB (must be a multiple of 256 KB)
    static let requestTimeout: TimeInterval = 30      // a chunk that makes no progress for 30 s is retried

    typealias TokenProvider = @Sendable () async throws -> String

    // MARK: Folder

    /// The "Capro" folder in your Drive (created once, then remembered).
    static func ensureFolder(token: TokenProvider) async throws -> String {
        if let saved = UserDefaults.standard.string(forKey: "drive.folderID") {
            do {
                let info = try await request("GET", "https://www.googleapis.com/drive/v3/files/\(saved)?fields=id,trashed", token: token)
                if info["trashed"] as? Bool != true { return saved }
            } catch DriveError.http(let code, _) where code == 404 {
                // The folder was deleted: make a new one below.
            }
            // Any other error (no internet, timeout) is thrown above — it must not create a second "Capro" folder.
        }
        let json = try await request("POST", "https://www.googleapis.com/drive/v3/files?fields=id", token: token, json: [
            "name": "Capro",
            "mimeType": "application/vnd.google-apps.folder",
        ])
        guard let id = json["id"] as? String else { throw DriveError.badResponse("folder") }
        UserDefaults.standard.set(id, forKey: "drive.folderID")
        return id
    }

    // MARK: Upload

    /// Uploads a file and returns its Drive file ID. `progress` gets 0…1. Cancel by cancelling the Task.
    static func upload(file: URL, name: String, folderID: String, token: TokenProvider,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let size = Int64((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0)
        guard size > 0 else { throw DriveError.badResponse("The exported file is empty.") }

        // 1. Start a resumable upload session
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id")!)
        start.httpMethod = "POST"
        start.timeoutInterval = requestTimeout
        start.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("video/mp4", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [folderID], "mimeType": "video/mp4"])
        let (startData, startResponse) = try await URLSession.shared.data(for: start)
        let startHTTP = startResponse as? HTTPURLResponse
        guard let http = startHTTP, (200..<300).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"), let sessionURL = URL(string: location) else {
            throw DriveError.http(startHTTP?.statusCode ?? 0, String(data: startData, encoding: .utf8) ?? "")
        }

        // 2. Send the file chunk by chunk
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var failures = 0
        progress(0)
        while true {
            try Task.checkCancellation()
            let length = Int(min(Int64(chunkSize), size - offset))
            try handle.seek(toOffset: UInt64(offset))
            let chunk = length > 0 ? (try handle.read(upToCount: length) ?? Data()) : Data()

            var put = URLRequest(url: sessionURL)
            put.httpMethod = "PUT"
            put.timeoutInterval = requestTimeout
            put.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
            put.setValue(String(chunk.count), forHTTPHeaderField: "Content-Length")
            put.setValue("bytes \(offset)-\(offset + Int64(chunk.count) - 1)/\(size)", forHTTPHeaderField: "Content-Range")

            do {
                let (data, response) = try await URLSession.shared.upload(for: put, from: chunk)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                switch code {
                case 200, 201:
                    progress(1)
                    let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                    guard let id = json["id"] as? String else { throw DriveError.badResponse("upload finished without a file id") }
                    return id
                case 308:
                    offset = nextOffset(from: response as? HTTPURLResponse) ?? offset
                    failures = 0
                    progress(Double(offset) / Double(size))
                case 401:
                    failures += 1           // token expired mid-upload: throw the old one away, get a new one, retry
                    if failures > 3 { throw DriveError.http(401, "unauthorized") }
                    await GoogleDriveAccount.shared.invalidateAccessToken()
                    try await Task.sleep(nanoseconds: UInt64(failures) * 500_000_000)
                case 404, 410:
                    throw DriveError.http(code, "The upload session expired. Please try sharing again.")
                case 500...599:
                    failures += 1
                    if failures > 5 { throw DriveError.http(code, "Google Drive is having trouble. Try again in a minute.") }
                    try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(failures))) * 500_000_000)
                    switch try? await uploadStatus(sessionURL: sessionURL, size: size, token: token) {
                    case .resumeAt(let confirmed)?: offset = confirmed
                    case .done(let id)?: progress(1); return id
                    case .expired?: throw DriveError.http(410, "The upload session expired. Please try sharing again.")
                    case nil: break
                    }
                default:
                    throw DriveError.http(code, String(data: data, encoding: .utf8) ?? "")
                }
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }   // you pressed Cancel
                // Network hiccup or a chunk that stalled for 30 s: ask Drive how much it has, then continue.
                failures += 1
                if failures > 5 { throw DriveError.badResponse("The upload kept failing (\(error.localizedDescription)). Check your internet and try again.") }
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(failures))) * 500_000_000)
                // The last chunk may have arrived even though its answer got lost: then Drive already has the file.
                switch try? await uploadStatus(sessionURL: sessionURL, size: size, token: token) {
                case .resumeAt(let confirmed)?:
                    offset = confirmed
                    progress(Double(offset) / Double(size))
                case .done(let id)?:
                    progress(1)
                    return id
                case .expired?:
                    throw DriveError.http(410, "The upload session expired. Please try sharing again.")
                case nil:
                    break
                }
            }
        }
    }

    /// "Range: bytes=0-12345" → 12346
    private static func nextOffset(from response: HTTPURLResponse?) -> Int64? {
        guard let range = response?.value(forHTTPHeaderField: "Range"),
              let last = range.split(separator: "-").last, let end = Int64(last) else { return 0 }
        return end + 1
    }

    enum UploadStatus {
        case resumeAt(Int64)
        case done(String)
        case expired
    }

    /// Asks Drive how much of the file it has. 308 = keep going from there; 200/201 = it's all there (file id);
    /// 404/410 = the session is gone. Before, every answer without a Range header meant "start from 0" —
    /// a finished multi-GB upload whose last answer got lost was sent again from the beginning.
    private static func uploadStatus(sessionURL: URL, size: Int64, token: TokenProvider) async throws -> UploadStatus {
        var status = URLRequest(url: sessionURL)
        status.httpMethod = "PUT"
        status.timeoutInterval = requestTimeout
        status.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        status.setValue("0", forHTTPHeaderField: "Content-Length")
        status.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
        let (data, response) = try await URLSession.shared.data(for: status)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 308:
            return .resumeAt(nextOffset(from: response as? HTTPURLResponse) ?? 0)
        case 200, 201:
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            guard let id = json["id"] as? String else { throw DriveError.badResponse("upload finished without a file id") }
            return .done(id)
        case 404, 410:
            return .expired
        default:
            throw DriveError.http(code, "upload status")
        }
    }

    // MARK: Sharing

    /// Turns on "anyone with the link can view". Returns the permission id (needed to stop sharing).
    static func makePublic(fileID: String, token: TokenProvider) async throws -> String {
        let json = try await request("POST", "https://www.googleapis.com/drive/v3/files/\(fileID)/permissions?fields=id",
                                     token: token, json: ["role": "reader", "type": "anyone"])
        return json["id"] as? String ?? "anyoneWithLink"
    }

    /// Turns the public link off again (the video stays in your Drive, private).
    static func stopSharing(fileID: String, permissionID: String, token: TokenProvider) async throws {
        _ = try await request("DELETE", "https://www.googleapis.com/drive/v3/files/\(fileID)/permissions/\(permissionID)", token: token)
    }

    /// Your own Capro share page address (optional). Empty = the public Capro page below.
    static let sharePageKey = "share.pageAddress"
    /// Off = plain Google Drive links.
    static let useSharePageKey = "share.usePage"
    /// The open-source Capro watch page (a static page that plays any shared Google Drive video).
    static let defaultSharePage = "https://fazinflo28.github.io/capro/watch/"

    static var usesSharePage: Bool { UserDefaults.standard.object(forKey: useSharePageKey) as? Bool ?? true }

    static var sharePageAddress: String {
        let custom = (UserDefaults.standard.string(forKey: sharePageKey) ?? "").trimmingCharacters(in: .whitespaces)
        return custom.isEmpty ? defaultSharePage : custom
    }

    /// The link people get: the Capro page playing the video (like Loom), or the plain Drive link.
    static func shareLink(for fileID: String, title: String, date: Date) -> String {
        let base = sharePageAddress
        guard usesSharePage, var parts = URLComponents(string: base), parts.scheme?.hasPrefix("http") == true else {
            return link(for: fileID)
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        parts.queryItems = [URLQueryItem(name: "v", value: fileID),
                            URLQueryItem(name: "t", value: title),
                            URLQueryItem(name: "d", value: formatter.string(from: date))]
        return parts.url?.absoluteString ?? link(for: fileID)
    }

    static func link(for fileID: String) -> String {
        "https://drive.google.com/file/d/\(fileID)/view?usp=sharing"
    }

    // MARK: JSON requests

    @discardableResult
    static func request(_ method: String, _ url: String, token: TokenProvider, json: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        request.timeoutInterval = requestTimeout
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw DriveError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
