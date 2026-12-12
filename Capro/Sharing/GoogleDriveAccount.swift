import AppKit
import CryptoKit
import Foundation
import Network
import Security

/// Small wrapper around the macOS Keychain (where your Google login is kept safely).
enum Keychain {
    private static let service = "Capro.GoogleDrive"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        if let value = read(key, service: service) { return value }
        // Renamed from ProRecord: reuse your existing Google login once, then keep it under Capro.
        if let old = read(key, service: Migration.oldKeychainService) {
            set(old, for: key)
            return old
        }
        return nil
    }

    private static func read(_ key: String, service: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum DriveError: LocalizedError {
    case notSetUp
    case notConnected
    case signInCancelled(String)
    case http(Int, String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "Google Drive isn't set up yet. Open Settings → Google Drive and paste your Client ID and Client secret."
        case .notConnected: return "Not connected to Google Drive. Click Connect Google Drive."
        case .signInCancelled(let s): return "Google sign-in didn't finish: \(s)"
        case .http(let code, let message): return DriveError.friendly(code: code, message: message)
        case .badResponse(let s): return "Google Drive sent an unexpected answer: \(s)"
        }
    }

    static func friendly(code: Int, message: String) -> String {
        let m = message.lowercased()
        if m.contains("accessnotconfigured") || m.contains("has not been used") || m.contains("is disabled") {
            return "The Google Drive API is turned off for your Google Cloud project. Open console.cloud.google.com → APIs & Services → Library → Google Drive API → Enable, then try again."
        }
        if m.contains("storagequotaexceeded") || m.contains("quota") && m.contains("storage") {
            return "Your Google Drive is full. Free up space or buy more storage, then try again."
        }
        if code == 401 { return "Your Google sign-in expired. Click Connect Google Drive again." }
        if m.contains("invalid_client") { return "The Client ID or Client secret is wrong. Copy them again from Google Cloud (Clients → your Desktop client)." }
        if m.contains("invalid_grant") { return "Google ended this sign-in (this happens after 7 days while the app is in Testing). Publish the app (Audience → Publish) and connect again." }
        return "Google Drive error \(code): \(message)"
    }
}

/// Your Google Drive connection: sign in (in the browser), keep the login in the Keychain,
/// and hand out fresh access tokens. Uses only the "drive.file" permission — Capro can see
/// and change ONLY the files it uploads, nothing else in your Drive.
@MainActor
final class GoogleDriveAccount: ObservableObject {
    static let shared = GoogleDriveAccount()
    static let scope = "https://www.googleapis.com/auth/drive.file"

    @Published var clientID: String { didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "drive.clientID") } }
    @Published var clientSecret: String { didSet { Keychain.set(clientSecret.trimmingCharacters(in: .whitespacesAndNewlines), for: "clientSecret") } }
    @Published private(set) var email: String?
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published var errorMessage: String?

    private var accessToken: String?
    private var accessExpiry = Date.distantPast

    var isSetUp: Bool { !trimmedID.isEmpty && !trimmedSecret.isEmpty }
    private var trimmedID: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedSecret: String { clientSecret.trimmingCharacters(in: .whitespacesAndNewlines) }

    private init() {
        clientID = UserDefaults.standard.string(forKey: "drive.clientID") ?? ""
        clientSecret = Keychain.get("clientSecret") ?? ""
        email = UserDefaults.standard.string(forKey: "drive.email")
        isConnected = Keychain.get("refreshToken") != nil
    }

    // MARK: Sign in

    func connect() async {
        guard isSetUp else { errorMessage = DriveError.notSetUp.localizedDescription; return }
        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }
        do {
            let receiver = LoopbackReceiver()
            let port = try await receiver.start()
            let redirect = "http://127.0.0.1:\(port)"
            let verifier = Self.randomVerifier()
            let challenge = Self.challenge(for: verifier)
            var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: trimmedID),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: Self.scope),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
            ]
            NSWorkspace.shared.open(components.url!)
            ErrorLog.shared.note("Google sign-in opened in the browser")

            let code = try await withTimeout(seconds: 300, what: "Google sign-in") {
                try await receiver.waitForCode()
            }
            receiver.stop()

            let json = try await Self.postForm("https://oauth2.googleapis.com/token", [
                "code": code, "client_id": trimmedID, "client_secret": trimmedSecret,
                "redirect_uri": redirect, "grant_type": "authorization_code", "code_verifier": verifier,
            ])
            guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String else {
                throw DriveError.badResponse("no tokens")
            }
            Keychain.set(refresh, for: "refreshToken")
            accessToken = access
            accessExpiry = Date().addingTimeInterval((json["expires_in"] as? Double ?? 3600) - 60)
            isConnected = true
            await loadEmail()
            ErrorLog.shared.note("Connected to Google Drive")
        } catch {
            errorMessage = error.localizedDescription
            ErrorLog.shared.log("Google Drive connect: \(error.localizedDescription)", projectFolder: nil)
        }
    }

    func disconnect() {
        if let refresh = Keychain.get("refreshToken") {
            var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke?token=\(refresh)")!)
            request.httpMethod = "POST"
            URLSession.shared.dataTask(with: request).resume()       // tell Google; ignore the answer
        }
        Keychain.set(nil, for: "refreshToken")
        UserDefaults.standard.removeObject(forKey: "drive.email")
        UserDefaults.standard.removeObject(forKey: "drive.folderID")
        accessToken = nil
        email = nil
        isConnected = false
    }

    /// Google said the token is no longer valid (before its expiry time): the next call gets a fresh one.
    func invalidateAccessToken() {
        accessToken = nil
        accessExpiry = .distantPast
    }

    /// A working access token (refreshed automatically when it is about to expire).
    func validAccessToken() async throws -> String {
        if let accessToken, Date() < accessExpiry { return accessToken }
        guard isSetUp else { throw DriveError.notSetUp }
        guard let refresh = Keychain.get("refreshToken") else { throw DriveError.notConnected }
        let json = try await Self.postForm("https://oauth2.googleapis.com/token", [
            "client_id": trimmedID, "client_secret": trimmedSecret,
            "refresh_token": refresh, "grant_type": "refresh_token",
        ])
        guard let access = json["access_token"] as? String else { throw DriveError.badResponse("no access token") }
        accessToken = access
        accessExpiry = Date().addingTimeInterval((json["expires_in"] as? Double ?? 3600) - 60)
        return access
    }

    private func loadEmail() async {
        guard let token = try? await validAccessToken(),
              let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let (data, _) = try? await URLSession.shared.data(for: request),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let user = json["user"] as? [String: Any], let mail = user["emailAddress"] as? String {
            email = mail
            UserDefaults.standard.set(mail, forKey: "drive.email")
        }
    }

    // MARK: Helpers

    static func postForm(_ url: String, _ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (json["error_description"] as? String) ?? (json["error"] as? String) ?? String(data: data, encoding: .utf8) ?? ""
            throw DriveError.http(code, "\(json["error"] as? String ?? "") \(message)")
        }
        return json
    }

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// A tiny web server on 127.0.0.1 that receives Google's sign-in answer from your browser.
/// It only listens on your own Mac (not the network) and only during sign-in.
final class LoopbackReceiver: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "Capro.oauth")
    private var codeContinuation: CheckedContinuation<String, Error>?
    private var early: Result<String, Error>?       // answer that arrived before anyone was waiting
    private let once = OnceFlag()

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let started = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if started.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if started.claim() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitForCode() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let early = self.early {
                    continuation.resume(with: early)
                } else {
                    self.codeContinuation = continuation
                }
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let path = firstLine.components(separatedBy: " ").dropFirst().first ?? ""
            let items = URLComponents(string: "http://localhost\(path)")?.queryItems ?? []
            let code = items.first { $0.name == "code" }?.value
            let error = items.first { $0.name == "error" }?.value

            let ok = code != nil
            let body = """
            <html><body style="background:#050309;color:#fff;font-family:-apple-system;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">
            <div style="text-align:center"><div style="font-size:42px">\(ok ? "✓" : "✕")</div>
            <h2>\(ok ? "Capro is connected to Google Drive" : "Sign-in didn't finish")</h2>
            <p style="color:#aaa">You can close this tab and go back to Capro.</p></div></body></html>
            """
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in connection.cancel() })

            guard code != nil || error != nil else { return }     // e.g. the browser asking for favicon.ico
            if self.once.claim() {
                let result: Result<String, Error> = code.map { .success($0) }
                    ?? .failure(DriveError.signInCancelled(error ?? "unknown"))
                if let waiting = self.codeContinuation {
                    waiting.resume(with: result)
                    self.codeContinuation = nil
                } else {
                    self.early = result
                }
            }
        }
    }
}
