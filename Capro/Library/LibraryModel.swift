import AppKit
@preconcurrency import AVFoundation
import Foundation

/// One recording in the Library.
struct LibraryItem: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    let name: String
    let date: Date
    let duration: Double
    let hasCamera: Bool
    let exportCount: Int
    let folder: URL?          // nil = not in a folder ("Unsorted")
    let shareLink: String?    // latest public Google Drive link, if any
}

/// A folder in the Library (a real folder inside your save location).
struct LibraryFolder: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    let name: String
}

extension Notification.Name {
    /// Posted after a recording is saved, so an open Library refreshes itself.
    static let caproLibraryChanged = Notification.Name("CaproLibraryChanged")
}

/// Finds recordings in the save folder, and creates / renames / deletes folders and moves recordings.
/// Folders are real folders, so Finder shows the same organisation.
@MainActor
final class LibraryModel: ObservableObject {
    enum Place: Hashable {
        case all, unsorted, folder(URL)
    }

    @Published private(set) var folders: [LibraryFolder] = []
    @Published private(set) var items: [LibraryItem] = []
    @Published var place: Place = .all
    @Published var search = ""
    @Published var errorMessage: String?
    @Published private(set) var isLoading = false

    var root: URL { ProjectStore.rootFolder }

    var visibleItems: [LibraryItem] {
        let inPlace: [LibraryItem]
        switch place {
        case .all: inPlace = items
        case .unsorted: inPlace = items.filter { $0.folder == nil }
        case .folder(let url): inPlace = items.filter { $0.folder?.standardizedFileURL == url.standardizedFileURL }
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        let filtered = q.isEmpty ? inPlace : inPlace.filter { $0.name.localizedCaseInsensitiveContains(q) }
        return filtered.sorted { $0.date > $1.date }
    }

    func count(in place: Place) -> Int {
        switch place {
        case .all: return items.count
        case .unsorted: return items.filter { $0.folder == nil }.count
        case .folder(let url): return items.filter { $0.folder?.standardizedFileURL == url.standardizedFileURL }.count
        }
    }

    var placeTitle: String {
        switch place {
        case .all: return "All Recordings"
        case .unsorted: return "Unsorted"
        case .folder(let url): return url.lastPathComponent
        }
    }

    // MARK: Scanning

    private var reloadGeneration = 0

    func reload() {
        let root = self.root
        isLoading = true
        reloadGeneration += 1
        let generation = reloadGeneration
        Task.detached(priority: .userInitiated) {
            let result = LibraryModel.scan(root: root)
            await MainActor.run {
                // A slower, older scan must not overwrite a newer one (a trashed recording came back).
                guard generation == self.reloadGeneration else { return }
                self.folders = result.folders
                self.items = result.items
                self.isLoading = false
                if case .folder(let url) = self.place, !result.folders.contains(where: { $0.url == url }) {
                    self.place = .all
                }
            }
        }
    }

    /// A recording folder: has project.json — or at least raw.mov (e.g. the app quit before project.json was saved).
    nonisolated private static func isProject(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent(ProjectStore.projectName).path)
            || fm.fileExists(atPath: url.appendingPathComponent(ProjectStore.rawVideoName).path)
    }

    nonisolated private static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let list = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                   options: [.skipsHiddenFiles])) ?? []
        return list.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    nonisolated private static func item(at url: URL, folder: URL?) -> LibraryItem {
        let project = try? ProjectStore.read(ProjectFile.self, from: url.appendingPathComponent(ProjectStore.projectName))
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
        let exports = (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("Exports").path))?
            .filter { $0.hasSuffix(".mp4") }.count ?? 0
        return LibraryItem(url: url, name: url.lastPathComponent, date: project?.createdAt ?? created,
                           duration: project?.durationSeconds ?? 0, hasCamera: project?.camera != nil,
                           exportCount: exports, folder: folder,
                           shareLink: project?.shares?.last(where: { $0.isPublic })?.link)
    }

    nonisolated static func scan(root: URL) -> (folders: [LibraryFolder], items: [LibraryItem]) {
        var folders: [LibraryFolder] = []
        var items: [LibraryItem] = []
        for dir in subfolders(of: root) {
            if isProject(dir) {
                items.append(item(at: dir, folder: nil))
            } else {
                folders.append(LibraryFolder(url: dir, name: dir.lastPathComponent))
                for sub in subfolders(of: dir) where isProject(sub) {
                    items.append(item(at: sub, folder: dir))
                }
            }
        }
        folders.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (folders, items)
    }

    // MARK: Folders

    func createFolder(named name: String = "New Folder") {
        let url = uniqueURL(in: root, name: cleaned(name))
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            reload()
            place = .folder(url)
        } catch { fail("Could not create the folder: \(error.localizedDescription)") }
    }

    /// Refuses (with a message) when a recording is being recorded or is open in an editor.
    private func refuseIfBusy(_ urls: [URL]) -> Bool {
        guard let busy = urls.first(where: { BusyFolders.isBusy($0) }) else { return false }
        fail("\"\(busy.lastPathComponent)\" is being recorded or is open in the editor. Stop the recording or close the editor first.")
        return true
    }

    func rename(folder: LibraryFolder, to newName: String) {
        let name = cleaned(newName)
        guard !name.isEmpty, name != folder.name else { return }
        guard !refuseIfBusy([folder.url]) else { return }
        let target = uniqueURL(in: root, name: name)
        do {
            try FileManager.default.moveItem(at: folder.url, to: target)
            if place == .folder(folder.url) { place = .folder(target) }
            reload()
        } catch { fail("Could not rename the folder: \(error.localizedDescription)") }
    }

    /// Deletes a folder. Recordings inside are kept and moved back to Unsorted.
    func delete(folder: LibraryFolder) {
        guard !refuseIfBusy([folder.url]) else { return }
        var stuck: [String] = []
        for sub in Self.subfolders(of: folder.url) where Self.isProject(sub) {
            do {
                try FileManager.default.moveItem(at: sub, to: uniqueURL(in: root, name: sub.lastPathComponent))
            } catch {
                stuck.append(sub.lastPathComponent)
            }
        }
        // Never put recordings in the Trash by accident: if one could not be moved out, keep the folder.
        guard stuck.isEmpty else {
            fail("The folder was kept because these recordings could not be moved out of it: \(stuck.joined(separator: ", ")).")
            reload()
            return
        }
        NSWorkspace.shared.recycle([folder.url]) { _, error in
            Task { @MainActor in
                if let error { self.fail("Could not remove the folder: \(error.localizedDescription)") }
                self.reload()
            }
        }
        if place == .folder(folder.url) { place = .all }
    }

    // MARK: Recordings

    /// Move recordings (from drag & drop or the menu) into a folder, or back to Unsorted.
    @discardableResult
    func move(_ urls: [URL], to destination: Place) -> Bool {
        let target: URL
        switch destination {
        case .all, .unsorted: target = root
        case .folder(let url): target = url
        }
        guard !refuseIfBusy(urls) else { return false }
        var moved = false
        for url in urls where Self.isProject(url) {
            guard url.deletingLastPathComponent().standardizedFileURL != target.standardizedFileURL else { continue }
            do {
                try FileManager.default.moveItem(at: url, to: uniqueURL(in: target, name: url.lastPathComponent))
                moved = true
            } catch { fail("Could not move \(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if moved { reload() }
        return moved
    }

    func rename(item: LibraryItem, to newName: String) {
        let name = cleaned(newName)
        guard !name.isEmpty, name != item.name else { return }
        guard !refuseIfBusy([item.url]) else { return }
        do {
            try FileManager.default.moveItem(at: item.url,
                                             to: uniqueURL(in: item.url.deletingLastPathComponent(), name: name))
            reload()
        } catch { fail("Could not rename: \(error.localizedDescription)") }
    }

    func trash(_ item: LibraryItem) { trash([item.url]) }

    /// Moves several recordings to the Trash (you can put them back from the Trash in Finder).
    func trash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard !refuseIfBusy(urls) else { return }
        NSWorkspace.shared.recycle(urls) { _, error in
            Task { @MainActor in
                if let error { self.fail("Could not move to Trash: \(error.localizedDescription)") }
                self.reload()
            }
        }
    }

    // MARK: Helpers

    private func cleaned(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func uniqueURL(in folder: URL, name: String) -> URL {
        var url = folder.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n)", isDirectory: true)
            n += 1
        }
        return url
    }

    private func fail(_ message: String) {
        ErrorLog.shared.log(message, projectFolder: nil)
        errorMessage = message
    }
}

/// Small preview pictures for the Library (saved as thumbnail.jpg in each project, so they load instantly).
enum Thumbnails {
    private static let cache = NSCache<NSURL, NSImage>()

    static func image(for project: URL) async -> NSImage? {
        if let cached = cache.object(forKey: project as NSURL) { return cached }
        let file = project.appendingPathComponent("thumbnail.jpg")
        if let img = NSImage(contentsOf: file) {
            cache.setObject(img, forKey: project as NSURL)
            return img
        }
        let asset = AVURLAsset(url: project.appendingPathComponent(ProjectStore.rawVideoName))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 640, height: 400)
        generator.appliesPreferredTrackTransform = true
        let length = (try? await asset.load(.duration).seconds) ?? 0
        guard let result = try? await generator.image(at: CMTime(seconds: min(1, length / 2), preferredTimescale: 600)) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: result.image)
        if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
            try? data.write(to: file)
        }
        let img = NSImage(cgImage: result.image, size: NSSize(width: result.image.width, height: result.image.height))
        cache.setObject(img, forKey: project as NSURL)
        return img
    }
}
