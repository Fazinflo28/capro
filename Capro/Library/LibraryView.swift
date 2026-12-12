import AppKit
import SwiftUI

/// The Library window: every recording in one place, organised in folders (drag & drop).
struct LibraryView: View {
    @StateObject private var model = LibraryModel()
    @Environment(\.openWindow) private var openWindow

    // Folder rename happens right in the sidebar (double-click or right-click → Rename)
    @State private var editingFolder: URL?
    @State private var folderEditName = ""
    // Selection (click, ⌘-click, ⇧-click, ⌘A) and inline rename (like Finder)
    @State private var selection: Set<URL> = []
    @State private var lastClicked: URL?
    @State private var editingItem: URL?
    @State private var editName = ""
    @State private var confirmTrash = false
    @FocusState private var searchFocused: Bool
    /// Keyboard shortcuts are off while you type (search box or renaming), so Backspace / ⌘A edit the text.
    private var typing: Bool { searchFocused || editingItem != nil || editingFolder != nil }

    private func startFolderRename(_ folder: LibraryFolder) {
        editingItem = nil
        folderEditName = folder.name
        editingFolder = folder.url
    }

    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 16)]

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            HStack(spacing: 0) {
                sidebar.frame(width: 230)
                Rectangle().fill(Theme.hairline).frame(width: 1)
                content
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .preferredColorScheme(.dark)
        .onAppear { model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .caproLibraryChanged)) { _ in model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.reload() }
        .confirmationDialog(trashTitle, isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { trashSelection() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can put them back from the Trash in Finder.")
        }
        .onChange(of: model.place) { _, _ in selection = []; editingItem = nil }
        .onChange(of: model.search) { _, _ in selection = selection.intersection(Set(model.visibleItems.map(\.url))) }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "square.grid.2x2.fill").foregroundStyle(Theme.accent)
                Text("Library").font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .padding(.top, 34)
            .padding(.bottom, 10)

            PlaceRow(title: "All Recordings", icon: "film.stack", count: model.count(in: .all),
                     selected: model.place == .all) { model.place = .all }
                .dropDestination(for: URL.self) { urls, _ in model.move(urls, to: .unsorted) }
            PlaceRow(title: "Unsorted", icon: "tray", count: model.count(in: .unsorted),
                     selected: model.place == .unsorted) { model.place = .unsorted }
                .dropDestination(for: URL.self) { urls, _ in model.move(urls, to: .unsorted) }

            HStack {
                Text("FOLDERS").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.createFolder()
                    if case .folder(let url) = model.place {        // name it right away
                        folderEditName = url.lastPathComponent
                        editingFolder = url
                    }
                } label: { Image(systemName: "folder.badge.plus") }
                    .buttonStyle(.borderless)
                    .help("New folder")
            }
            .padding(.top, 14)
            .padding(.horizontal, 6)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(model.folders) { folder in
                        FolderRow(folder: folder, count: model.count(in: .folder(folder.url)),
                                  selected: model.place == .folder(folder.url),
                                  editing: editingFolder == folder.url,
                                  editName: $folderEditName,
                                  select: { model.place = .folder(folder.url) },
                                  startRename: { startFolderRename(folder) },
                                  commitRename: {
                                      let name = folderEditName
                                      editingFolder = nil
                                      model.rename(folder: folder, to: name)
                                  },
                                  cancelRename: { editingFolder = nil },
                                  drop: { urls in model.move(urls, to: .folder(folder.url)) })
                            .contextMenu {
                                Button("Rename…") { startFolderRename(folder) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                                Divider()
                                Button("Delete Folder (keeps recordings)", role: .destructive) { model.delete(folder: folder) }
                            }
                    }
                    if model.folders.isEmpty {
                        Text("Make folders to sort your videos. Drag recordings onto a folder to move them.")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.top, 4)
                    }
                }
            }
            Spacer(minLength: 0)
            Button {
                NSWorkspace.shared.open(model.root)
            } label: {
                Label("Open in Finder", systemImage: "folder")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .padding(.bottom, 14)
        }
        .padding(.horizontal, 12)
        .background(Color.white.opacity(0.02))
    }

    // MARK: Grid

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(model.placeTitle).font(.system(size: 20, weight: .bold, design: .rounded))
                Text("\(model.visibleItems.count)").foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $model.search).textFieldStyle(.plain).frame(width: 180)
                        .focused($searchFocused)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Button {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("New Recording", systemImage: "record.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(PressableStyle())
            }
            .padding(.top, 30)

            if let error = model.errorMessage {
                MessageBanner(text: error, isError: true) { model.errorMessage = nil }
            }

            selectionBar

            if model.visibleItems.isEmpty && !model.isLoading {
                VStack(spacing: 10) {
                    Image(systemName: "film").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.accent)
                    Text(model.search.isEmpty ? "No recordings here yet" : "Nothing matches “\(model.search)”")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(model.visibleItems) { item in
                            RecordingCard(item: item,
                                          selected: selection.contains(item.url),
                                          editing: editingItem == item.url,
                                          editName: $editName,
                                          open: { openWindow(id: "editor", value: item.url) },
                                          click: { click(item) },
                                          commitRename: { commitRename(item) },
                                          cancelRename: { editingItem = nil })
                                .draggable(item.url)
                                .contextMenu { menu(for: item) }
                        }
                    }
                    .padding(.bottom, 20)
                    .padding(.top, 2)
                }
                .scrollIndicators(.never)
                .background(Color.black.opacity(0.001).onTapGesture { selection = []; editingItem = nil })
            }
        }
        .padding(.horizontal, 22)
    }

    // MARK: Selection

    /// Shown while something is selected: Rename · Move to · Trash · Select all / Deselect.
    @ViewBuilder
    private var selectionBar: some View {
        let count = selection.count
        HStack(spacing: 8) {
            Button("Select All") { selectAll() }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(model.visibleItems.isEmpty || typing)
            if count > 0 {
                Text("\(count) selected").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.lilac)
                    .padding(.leading, 4)
                Button("Deselect") { selection = [] }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(typing)
                Spacer()
                Button { startRename() } label: { Label("Rename", systemImage: "pencil") }
                    .disabled(count != 1 || typing)
                    .keyboardShortcut(.return, modifiers: [])
                Menu {
                    Button("Unsorted") { moveSelection(to: .unsorted) }
                    ForEach(model.folders) { folder in
                        Button(folder.name) { moveSelection(to: .folder(folder.url)) }
                    }
                    Divider()
                    Button("New Folder with Selection") { moveSelectionToNewFolder() }
                } label: { Label("Move to", systemImage: "folder") }
                .fixedSize()
                Button(role: .destructive) { confirmTrash = true } label: { Label("Move to Trash", systemImage: "trash") }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(typing)
            } else {
                Text("Click to select · ⌘-click or ⇧-click for more · Return to rename")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }

    private var trashTitle: String {
        selection.count == 1 ? "Move this recording to the Trash?" : "Move \(selection.count) recordings to the Trash?"
    }

    private func click(_ item: LibraryItem) {
        editingItem = nil
        let flags = NSEvent.modifierFlags
        let visible = model.visibleItems.map(\.url)
        if flags.contains(.shift), let anchor = lastClicked,
           let a = visible.firstIndex(of: anchor), let b = visible.firstIndex(of: item.url) {
            selection.formUnion(visible[min(a, b)...max(a, b)])
        } else if flags.contains(.command) {
            if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) }
            lastClicked = item.url
        } else {
            selection = [item.url]
            lastClicked = item.url
        }
    }

    private func selectAll() {
        editingItem = nil
        selection = Set(model.visibleItems.map(\.url))
    }

    private func startRename(_ item: LibraryItem? = nil) {
        guard let target = item ?? model.visibleItems.first(where: { selection.contains($0.url) }) else { return }
        selection = [target.url]
        editName = target.name
        editingItem = target.url
    }

    private func commitRename(_ item: LibraryItem) {
        let name = editName
        editingItem = nil
        selection = []
        model.rename(item: item, to: name)
    }

    private func moveSelection(to place: LibraryModel.Place) {
        model.move(Array(selection), to: place)
        selection = []
    }

    private func moveSelectionToNewFolder() {
        let urls = Array(selection)
        model.createFolder()
        if case .folder(let folder) = model.place { model.move(urls, to: .folder(folder)) }
        selection = []
    }

    private func trashSelection() {
        model.trash(Array(selection))
        selection = []
    }

    @ViewBuilder
    private func menu(for item: LibraryItem) -> some View {
        Button("Open in Editor") { openWindow(id: "editor", value: item.url) }
        Button("Play Original") { NSWorkspace.shared.open(item.url.appendingPathComponent(ProjectStore.rawVideoName)) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        if let link = item.shareLink {
            Divider()
            Button("Copy Share Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
            }
            Button("Open Share Link") { if let url = URL(string: link) { NSWorkspace.shared.open(url) } }
        }
        Divider()
        // Right-clicking a selected card acts on the whole selection.
        let targets: [URL] = selection.contains(item.url) && selection.count > 1 ? Array(selection) : [item.url]
        Button("Rename…") { startRename(item) }
            .disabled(targets.count > 1)
        Menu(targets.count > 1 ? "Move \(targets.count) to" : "Move to") {
            Button("Unsorted") { model.move(targets, to: .unsorted); selection = [] }
            ForEach(model.folders) { folder in
                Button(folder.name) { model.move(targets, to: .folder(folder.url)); selection = [] }
            }
        }
        Divider()
        Button(targets.count > 1 ? "Move \(targets.count) to Trash" : "Move to Trash", role: .destructive) {
            selection = Set(targets)
            confirmTrash = true
        }
    }
}

private struct PlaceRow: View {
    let title: String
    let icon: String
    let count: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(selected ? Theme.accent : .secondary)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer()
                Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct FolderRow: View {
    let folder: LibraryFolder
    let count: Int
    let selected: Bool
    var editing = false
    @Binding var editName: String
    let select: () -> Void
    var startRename: () -> Void = {}
    var commitRename: () -> Void = {}
    var cancelRename: () -> Void = {}
    let drop: ([URL]) -> Bool
    @State private var targeted = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                Image(systemName: targeted ? "folder.fill.badge.plus" : (selected ? "folder.fill" : "folder"))
                    .frame(width: 18)
                    .foregroundStyle(selected || targeted ? Theme.accent : .secondary)
                if editing {
                    TextField("Folder name", text: $editName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .focused($focused)
                        .onSubmit(commitRename)
                        .onExitCommand(perform: cancelRename)
                        .onAppear { focused = true }
                } else {
                    Text(folder.name).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                        .help("Double-click to rename")
                }
                Spacer()
                Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected || targeted ? Theme.accentSoft : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(targeted ? Theme.accent : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !editing { startRename() } })
        .dropDestination(for: URL.self) { urls, _ in drop(urls) } isTargeted: { targeted = $0 }
        .animation(.easeOut(duration: 0.12), value: targeted)
    }
}

/// One recording: thumbnail, name, date and length. Double-click to edit; drag onto a folder to move.
struct RecordingCard: View {
    let item: LibraryItem
    var selected = false
    var editing = false
    @Binding var editName: String
    let open: () -> Void
    var click: () -> Void = {}
    var commitRename: () -> Void = {}
    var cancelRename: () -> Void = {}
    @State private var thumbnail: NSImage?
    @State private var hovering = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.white.opacity(0.04)
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFill()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(Self.duration(item.duration))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                        .padding(7)
                }
                .overlay {
                    if hovering {
                        Image(systemName: "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .frame(width: 44, height: 44)
                            .background(Theme.accent, in: Circle())
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : (hovering ? Theme.accent.opacity(0.6) : Theme.hairline),
                                  lineWidth: selected ? 2.5 : 1))
                .overlay(alignment: .topLeading) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Theme.accent)
                            .padding(8)
                    }
                }

            if editing {
                TextField("Name", text: $editName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))
                    .focused($nameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand(perform: cancelRename)
                    .onAppear { nameFocused = true }
            } else {
                Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    .foregroundStyle(selected ? Theme.lilac : .primary)
            }
            HStack(spacing: 8) {
                Text(item.date, format: .dateTime.day().month().hour().minute())
                if item.hasCamera { Image(systemName: "video.fill") }
                if item.exportCount > 0 { Label("\(item.exportCount)", systemImage: "square.and.arrow.up") }
                if item.shareLink != nil {
                    Image(systemName: "link").foregroundStyle(Theme.accent).help("Shared with a link")
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: open)
        .simultaneousGesture(TapGesture(count: 1).onEnded { if !editing { click() } })
        .animation(.easeOut(duration: 0.12), value: hovering)
        // Include the length: a recording first listed while still recording gets its picture once it's saved.
        .task(id: "\(item.url.path)|\(item.duration)") { thumbnail = await Thumbnails.image(for: item.url) }
        .help("Double-click to open in the editor · drag onto a folder to move")
    }

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
