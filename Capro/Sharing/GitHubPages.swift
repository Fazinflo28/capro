import AppKit
@preconcurrency import AVFoundation
import Foundation

/// Short share links with a preview card (thumbnail + title) and a transcript, using the GitHub Pages site we
/// already have: for every share Capro adds a tiny page `v/<code>/` (+ its thumbnail) to your capro repository.
/// The video itself stays in your Google Drive. Needs a GitHub token with "Contents: Read and write" on that repo.
enum GitHubPages {
    static let repoKey = "share.githubRepo"
    static let tokenKeychainKey = "github.pagesToken"
    static let defaultRepo = "Fazinflo28/capro"

    static var repo: String {
        let r = (UserDefaults.standard.string(forKey: repoKey) ?? "").trimmingCharacters(in: .whitespaces)
        return r.isEmpty ? defaultRepo : r
    }

    static var token: String? {
        let t = Keychain.get(tokenKeychainKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }

    static func setToken(_ value: String?) {
        let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set((clean?.isEmpty ?? true) ? nil : clean, for: tokenKeychainKey)
    }

    static var isConfigured: Bool { token != nil && parts != nil }

    static var parts: (owner: String, name: String)? {
        let bits = repo.split(separator: "/").map(String.init)
        guard bits.count == 2, !bits[0].isEmpty, !bits[1].isEmpty else { return nil }
        return (bits[0], bits[1])
    }

    /// e.g. https://fazinflo28.github.io/capro/
    static var siteBase: URL? {
        guard let p = parts else { return nil }
        return URL(string: "https://\(p.owner.lowercased()).github.io/\(p.name)/")
    }

    static func pageURL(code: String) -> URL? { siteBase?.appendingPathComponent("v/\(code)/") }

    /// Short, easy-to-read code (no 0/o/1/l confusion).
    static func newCode() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<7).map { _ in letters.randomElement()! })
    }

    // MARK: Publishing

    /// Builds the page from the live watch-page template (so pages always get the latest player).
    static func makePage(code: String, data: [String: Any], title: String, description: String) async throws -> String {
        guard let base = siteBase, let page = pageURL(code: code) else { throw RecorderError.setup("The GitHub repository name is not valid.") }
        let templateURL = base.appendingPathComponent("watch/index.html")
        var request = URLRequest(url: templateURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Capro", forHTTPHeaderField: "User-Agent")
        let (body, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, var html = String(data: body, encoding: .utf8),
              html.contains("<!--CAPRO-HEAD-->"), html.contains("<script id=\"capro-data\" type=\"application/json\">null</script>") else {
            throw RecorderError.setup("Could not load the Capro watch page template from \(templateURL.absoluteString).")
        }
        let thumb = page.appendingPathComponent("thumb.jpg").absoluteString
        let t = escape(title), d = escape(description)
        let head = """
        <base href="../../watch/">
        <meta property="og:type" content="video.other">
        <meta property="og:site_name" content="Capro">
        <meta property="og:title" content="\(t)">
        <meta property="og:description" content="\(d)">
        <meta property="og:image" content="\(thumb)">
        <meta property="og:image:width" content="1200">
        <meta property="og:image:height" content="675">
        <meta property="og:url" content="\(page.absoluteString)">
        <meta name="twitter:card" content="summary_large_image">
        <meta name="twitter:title" content="\(t)">
        <meta name="twitter:description" content="\(d)">
        <meta name="twitter:image" content="\(thumb)">
        <meta name="description" content="\(d)">
        """
        html = html.replacingOccurrences(of: "<!--CAPRO-HEAD-->", with: head)
        html = html.replacingOccurrences(of: "<title>Watch on Capro</title>", with: "<title>\(t) · Capro</title>")
        var payload = data
        payload["poster"] = thumb
        let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        // Safe inside <script>: never let the text close the tag.
        let jsonText = (String(data: json, encoding: .utf8) ?? "null").replacingOccurrences(of: "</", with: "<\\/")
        html = html.replacingOccurrences(of: "<script id=\"capro-data\" type=\"application/json\">null</script>",
                                         with: "<script id=\"capro-data\" type=\"application/json\">\(jsonText)</script>")
        return html
    }

    /// Adds docs/v/<code>/index.html and thumb.jpg to the repository (GitHub Pages publishes them).
    static func publish(code: String, html: String, thumbnail: Data?) async throws {
        if let thumbnail {
            try await putFile(path: "docs/v/\(code)/thumb.jpg", data: thumbnail, message: "Share page \(code): thumbnail")
        }
        try await putFile(path: "docs/v/\(code)/index.html", data: Data(html.utf8), message: "Share page \(code)")
    }

    /// Removes a share page (Stop sharing). Missing files are fine.
    static func remove(code: String) async throws {
        for name in ["index.html", "thumb.jpg"] {
            let path = "docs/v/\(code)/\(name)"
            guard let sha = try await fileSHA(path: path) else { continue }
            _ = try await api("DELETE", path: path, body: ["message": "Stop sharing \(code)", "sha": sha])
        }
    }

    /// GitHub Pages needs ~30–60 s to publish. Waits (max `timeout` s) until the page answers.
    static func waitUntilLive(_ url: URL, timeout: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return false }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.httpMethod = "HEAD"
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 { return true }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
        return false
    }

    /// Checks the token works for the repository (Settings → Test).
    static func check() async throws {
        guard let p = parts else { throw RecorderError.setup("Write the repository as owner/name, e.g. \(defaultRepo).") }
        let (data, response) = try await raw("GET", url: "https://api.github.com/repos/\(p.owner)/\(p.name)", body: nil)
        guard response.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw githubError(response.statusCode, data)
        }
        let perms = json["permissions"] as? [String: Any]
        if let push = perms?["push"] as? Bool, !push {
            throw RecorderError.setup("The token can read \(repo) but cannot change it. Give it Contents: Read and write.")
        }
    }

    // MARK: Thumbnail (preview-card picture)

    /// A 1200×675 picture from the exported video, with a play button so it reads as a video in chats.
    static func thumbnail(from video: URL) async -> Data? {
        let asset = AVURLAsset(url: video)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        let length = (try? await asset.load(.duration).seconds) ?? 0
        guard let frame = try? await generator.image(at: CMTime(seconds: min(1.5, max(0, length / 3)), preferredTimescale: 600)).image
        else { return nil }
        let W = 1200, H = 675
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.03, green: 0.02, blue: 0.04, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        // Fit the frame (vertical videos get dark side bars)
        let fw = CGFloat(frame.width), fh = CGFloat(frame.height)
        let k = min(CGFloat(W) / fw, CGFloat(H) / fh)
        let rect = CGRect(x: (CGFloat(W) - fw * k) / 2, y: (CGFloat(H) - fh * k) / 2, width: fw * k, height: fh * k)
        ctx.draw(frame, in: rect)
        // Play button
        let r: CGFloat = 54, cx = CGFloat(W) / 2, cy = CGFloat(H) / 2
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 24, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.setFillColor(CGColor(red: 0.49, green: 0.36, blue: 0.98, alpha: 0.95))
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx - 15, y: cy - 24))
        ctx.addLine(to: CGPoint(x: cx - 15, y: cy + 24))
        ctx.addLine(to: CGPoint(x: cx + 26, y: cy))
        ctx.closePath()
        ctx.fillPath()
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    // MARK: GitHub API

    private static func putFile(path: String, data: Data, message: String) async throws {
        var body: [String: Any] = ["message": message, "content": data.base64EncodedString()]
        if let sha = try await fileSHA(path: path) { body["sha"] = sha }      // replace if it exists
        _ = try await api("PUT", path: path, body: body)
    }

    private static func fileSHA(path: String) async throws -> String? {
        guard let p = parts else { return nil }
        let (data, response) = try await raw("GET", url: "https://api.github.com/repos/\(p.owner)/\(p.name)/contents/\(path)", body: nil)
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else { throw githubError(response.statusCode, data) }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["sha"] as? String
    }

    private static func api(_ method: String, path: String, body: [String: Any]) async throws -> Data {
        guard let p = parts else { throw RecorderError.setup("The GitHub repository name is not valid.") }
        let (data, response) = try await raw(method, url: "https://api.github.com/repos/\(p.owner)/\(p.name)/contents/\(path)", body: body)
        guard (200...299).contains(response.statusCode) else { throw githubError(response.statusCode, data) }
        return data
    }

    private static func raw(_ method: String, url: String, body: [String: Any]?) async throws -> (Data, HTTPURLResponse) {
        guard let token, let u = URL(string: url) else { throw RecorderError.setup("Add your GitHub token in Settings → Share page.") }
        var request = URLRequest(url: u, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Capro", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RecorderError.setup("GitHub did not answer.") }
        return (data, http)
    }

    private static func githubError(_ code: Int, _ data: Data) -> Error {
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
        switch code {
        case 401: return RecorderError.setup("GitHub token is not valid (or expired). Make a new one in Settings → Share page.")
        case 403, 404: return RecorderError.setup("The GitHub token has no access to \(repo). Give it access to that repository with Contents: Read and write. \(message)")
        default: return RecorderError.setup("GitHub error \(code): \(message)")
        }
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
