import AppKit
import SwiftUI

/// The editor window (Canvid-style layout):
/// top bar · left icon rail + settings panel · preview with toolbar + transport · timeline.
struct EditorView: View {
    @StateObject private var model: EditorModel
    @StateObject private var exportJob = ExportJob()
    @StateObject private var shareJob = ShareJob()
    @State private var showShare = false
    @State private var showSaveLook = false
    @State private var newLookName = ""
    @State private var showExport = false
    @State private var panelCollapsed = false
    @Environment(\.openWindow) private var openWindow

    init(folder: URL) {
        _model = StateObject(wrappedValue: EditorModel(folder: folder))
    }

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            RadialGradient(colors: [Theme.plum.opacity(0.45), .clear], center: .init(x: 0.6, y: 1.1),
                           startRadius: 0, endRadius: 900).ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                HStack(spacing: 10) {
                    sidePanel
                    previewArea
                }
                TimelineView(model: model)
                    .frame(height: 178)
                    .glass(cornerRadius: 14)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 6)

            if model.isLoading {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(Theme.lilac)
                    Text("Opening your recording…").foregroundStyle(.secondary)
                }
                .padding(30)
                .glass(cornerRadius: 18)
                .transition(.opacity)
            }
        }
        .frame(minWidth: 1180, minHeight: 760)
        .preferredColorScheme(.dark)
        .animation(Theme.spring, value: model.isLoading)
        .animation(Theme.spring, value: panelCollapsed)
        .sheet(isPresented: $showExport) {
            ExportSheet(model: model, job: exportJob, isPresented: $showExport)
        }
        .onDisappear { model.close() }
    }

    // MARK: Top bar

    private var topBar: some View {
        ZStack {
            HStack(spacing: 10) {
                Menu {
                    Button { openWindow(id: "library") } label: { Label("Library", systemImage: "square.grid.2x2") }
                    Button { openProject() } label: { Label("Open Project…", systemImage: "folder") }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([model.folder]) } label: {
                        Label("Show in Finder", systemImage: "magnifyingglass")
                    }
                    Divider()
                    Button { model.regenerateAutoZooms() } label: { Label("Re-detect Auto Zooms", systemImage: "wand.and.rays") }
                    Button { model.saveLookAsDefault() } label: { Label("Save Current Look as Default", systemImage: "star") }
                    Divider()
                    Button { openWindow(id: "main") } label: { Label("Back to Recorder", systemImage: "record.circle") }
                } label: {
                    Image(systemName: "line.3.horizontal")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 28)
                Text(model.projectName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.leading, 70)       // room for the window buttons

            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
                Text("Capro").font(Theme.logo(16)).tracking(-0.2)
            }
        }
        .frame(height: 34)
    }

    // MARK: Left: icon rail + panel

    private var sidePanel: some View {
        HStack(spacing: 0) {
            VStack(spacing: 6) {
                ForEach(EditorTab.allCases) { tab in
                    RailButton(icon: tab.icon, title: tab.title, selected: model.tab == tab && !panelCollapsed) {
                        withAnimation(Theme.spring) {
                            if model.tab == tab { panelCollapsed.toggle() } else { model.tab = tab; panelCollapsed = false }
                            if tab != .zoom { model.selectedZoomID = nil }
                        }
                    }
                }
                Spacer()
                RailButton(icon: "sidebar.left", title: panelCollapsed ? "Show" : "Hide", selected: false) {
                    withAnimation(Theme.spring) { panelCollapsed.toggle() }
                }
            }
            .padding(.vertical, 10)
            .frame(width: 68)

            if !panelCollapsed {
                Rectangle().fill(Theme.hairline).frame(width: 1)
                ScrollView {
                    EditorPanel(model: model)
                        .padding(14)
                        .id(model.tab)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
                .scrollIndicators(.never)
                .frame(width: 300)
            }
        }
        .glass(cornerRadius: 14)
    }

    // MARK: Right: preview

    private var previewArea: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(LookPreset.builtIn) { preset in
                        Button { model.apply(preset) } label: { Label(preset.name, systemImage: preset.icon) }
                    }
                    let mine = SavedLooks.all()
                    if !mine.isEmpty {
                        Divider()
                        Section("My Presets") {
                            ForEach(mine) { look in
                                Button { model.applyLook(look) } label: { Label(look.name, systemImage: "person.crop.square") }
                            }
                        }
                        Menu {
                            ForEach(mine) { look in
                                Button(role: .destructive) { model.deleteLook(look) } label: { Text(look.name) }
                            }
                        } label: { Label("Delete a Preset", systemImage: "trash") }
                    }
                    Divider()
                    Button {
                        newLookName = ""
                        showSaveLook = true
                    } label: { Label("Save Current Look as Preset…", systemImage: "plus.square.on.square") }
                    Button { model.saveLookAsDefault() } label: { Label("Use Current Look for New Recordings", systemImage: "star") }
                } label: {
                    Label("Presets", systemImage: "wand.and.stars")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .alert("Save preset", isPresented: $showSaveLook) {
                    TextField("Name, e.g. YouTube tutorial", text: $newLookName)
                    Button("Save") { model.saveLook(named: newLookName) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Saves the background, cursor, camera, zoom, color and audio settings so you can use them on any recording from the Presets menu.")
                }

                Spacer()

                ToolbarIcon(icon: "arrow.uturn.backward", help: "Undo (⌘Z)", enabled: model.canUndo) { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                ToolbarIcon(icon: "arrow.uturn.forward", help: "Redo (⇧⌘Z)", enabled: model.canRedo) { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])

                Button {
                    shareJob.reset()
                    showShare = true
                } label: {
                    Label("Share", systemImage: "link")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(model.isLoading)
                .help("Upload to Google Drive and copy a link (like Loom)")
                .sheet(isPresented: $showShare) {
                    ShareSheet(model: model, job: shareJob, isPresented: $showShare)
                }

                Button {
                    exportJob.reset()
                    showExport = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(LinearGradient(colors: [Theme.indigo, Theme.violet], startPoint: .leading, endPoint: .trailing),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model.isLoading)
            }

            GeometryReader { geo in
                let size = PreviewStage.fit(model.previewAspect, in: geo.size)
                ZStack {
                LayerView(layer: model.playerLayer, cornerRadius: 8)
                    .frame(width: size.width, height: size.height)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black)
                            .shadow(color: .black.opacity(0.6), radius: 20, y: 8)
                    )
                StillOverlay(still: model.still)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                }
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .onTapGesture { model.togglePlay() }
            }

            transportBar
        }
        .padding(12)
        .glass(cornerRadius: 14)
        .overlay(alignment: .top) {
            if let message = model.errorMessage {
                MessageBanner(text: message, isError: true) { model.errorMessage = nil }
                    .padding(.horizontal, 60).padding(.top, 54)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Theme.spring, value: model.errorMessage)
    }

    private var transportBar: some View {
        HStack(spacing: 14) {
            Menu {
                Picker("Aspect", selection: $model.state.settings.aspect) {
                    ForEach(OutputAspect.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Frame", selection: $model.state.settings.frameFit) {
                    ForEach(FrameFit.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(model.settings.aspect.label, systemImage: "aspectratio")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            HStack(spacing: 6) {
                Image(systemName: "minus.magnifyingglass").foregroundStyle(Theme.lilac.opacity(0.7))
                Slider(value: $model.timelineZoom, in: EditorModel.timelineZoomRange).frame(width: 90).tint(Theme.violet)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(Theme.lilac.opacity(0.7))
            }
            .font(.system(size: 12))
            .help("Zoom the timeline")

            Spacer()

            ClockLabel(clock: model.clock)
            ToolbarIcon(icon: "gobackward.5", help: "Back 5 seconds") { model.skip(-5) }
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Theme.plumGradient, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.lilac.opacity(0.35)))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressableStyle())
            .keyboardShortcut(.space, modifiers: [])
            ToolbarIcon(icon: "goforward.5", help: "Forward 5 seconds") { model.skip(5) }
            Text(Self.time(model.trimmedDuration)).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)

            Spacer()

            ToolbarIcon(icon: model.allMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        help: model.allMuted ? "Unmute audio" : "Mute audio",
                        enabled: !model.audioKinds.isEmpty) { model.toggleMuteAll() }
            Button { model.splitAtPlayhead() } label: { Label("Split", systemImage: "scissors") }
                .buttonStyle(.borderless)
                .keyboardShortcut("b", modifiers: .command)
                .help("Split the clip at the playhead (⌘B)")
            Button { model.deleteSelected() } label: { Label("Delete", systemImage: "trash") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(model.selectedClipID == nil && model.selectedZoomID == nil)
                .help("Delete the selected piece or zoom (⌫)")
            Button { model.addZoom() } label: { Label("Add Zoom", systemImage: "plus.magnifyingglass") }
                .buttonStyle(.borderless)
                .keyboardShortcut("k", modifiers: .command)
                .help("Add a zoom at the playhead (⌘K)")
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 6)
    }

    static func time(_ seconds: Double) -> String {
        let s = max(0, seconds)
        return String(format: "%02d:%02d.%d", Int(s) / 60, Int(s) % 60, Int((s * 10).truncatingRemainder(dividingBy: 10)))
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = ProjectStore.rootFolder
        panel.prompt = "Open"
        panel.message = "Choose a Capro recording folder"
        if panel.runModal() == .OK, let url = panel.url { openWindow(id: "editor", value: url) }
    }
}

/// Icon + label in the left rail. Selected = soft purple tile with a purple icon (no glow).
struct RailButton: View {
    let icon: String
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 22, height: 20)
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? Theme.accent : Color.white.opacity(hovering ? 0.9 : 0.55))
            .frame(width: 58, height: 50)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Theme.accentSoft : Color.white.opacity(hovering ? 0.05 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .help(title)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(Theme.spring, value: selected)
    }
}

struct ToolbarIcon: View {
    let icon: String
    let help: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? Theme.lilac : Color.white.opacity(0.25))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .help(help)
    }
}

/// Export window: resolution, frame rate, progress, cancel.
struct ExportSheet: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var job: ExportJob
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                IconBadge(systemName: "square.and.arrow.up", size: 30)
                Text("Export video").font(.system(size: 17, weight: .bold))
            }

            switch job.phase {
            case .idle, .cancelled, .failed:
                options
                if case .failed(let message) = job.phase {
                    MessageBanner(text: message, isError: true) { job.reset() }
                }
                if job.phase == .cancelled {
                    Text("Export cancelled.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Close") { isPresented = false }
                    Spacer()
                    Button {
                        job.start(model: model)
                    } label: {
                        Label("Export MP4", systemImage: "arrow.down.circle.fill").frame(minWidth: 130)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.violet)
                    .keyboardShortcut(.defaultAction)
                }
            case .running:
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView(value: job.progress).tint(Theme.violet)
                    HStack {
                        Text("Exporting… \(Int(job.progress * 100))%").font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button("Cancel", role: .cancel) { job.cancel() }
                    }
                    Text("If nothing moves for 30 seconds, the export stops by itself and tells you why.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .finished(let url):
                VStack(alignment: .leading, spacing: 10) {
                    Label("Done! Saved to \(url.lastPathComponent)", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    HStack {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Label("Show in Finder", systemImage: "folder") }
                        Button { NSWorkspace.shared.open(url) } label: { Label("Play", systemImage: "play.fill") }
                        Spacer()
                        Button("Close") { isPresented = false }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.ink)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(job.isRunning)
    }

    private var options: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                // "Mac screen" = the recording's own shape (.auto), like everywhere else in the editor.
                FormatButton(title: "Mac screen", subtitle: "Original", icon: "laptopcomputer",
                             selected: model.settings.aspect == .auto || model.settings.aspect == .mac) { model.useFormat(.auto) }
                FormatButton(title: "YouTube", subtitle: "16:9", icon: "play.rectangle.fill",
                             selected: model.settings.aspect == .wide) { model.useFormat(.wide) }
                FormatButton(title: "Reels · Shorts", subtitle: "9:16", icon: "iphone",
                             selected: model.settings.aspect == .vertical) { model.useFormat(.vertical) }
                FormatButton(title: "Instagram", subtitle: "1:1", icon: "square.fill",
                             selected: model.settings.aspect == .square) { model.useFormat(.square) }
            }
            Row("Resolution", icon: "rectangle.on.rectangle") {
                Picker("", selection: $model.state.settings.exportResolution) {
                    ForEach(ExportResolution.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 160)
            }
            Row("Frame rate", icon: "speedometer") {
                Picker("", selection: $model.state.settings.exportFPS) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 160)
            }
            Row("Aspect", icon: "aspectratio") {
                Picker("", selection: $model.state.settings.aspect) {
                    ForEach(OutputAspect.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 160)
            }
            Row("Frame", icon: "crop") {
                Picker("", selection: $model.state.settings.frameFit) {
                    ForEach(FrameFit.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 160)
            }
            if model.fillsFrame {
                Text("The screen fills the frame and smoothly follows your cursor — great for vertical videos.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let size = model.outputSize(shortSide: model.settings.exportResolution.shortSide)
            Text("MP4 · H.264 · \(Int(size.width))×\(Int(size.height)) · saved in the project's Exports folder")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Big platform buttons in the Export window (sets the aspect in one click).
struct FormatButton: View {
    let title: String
    let subtitle: String
    let icon: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.lilac)
                Text(title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .glass(cornerRadius: 12, highlighted: selected)
        }
        .buttonStyle(PressableStyle())
    }
}

/// The current time under the preview. Watches only the playback clock, so it can update
/// 30× a second without redrawing the rest of the editor.
struct ClockLabel: View {
    @ObservedObject var clock: PlaybackClock
    var body: some View {
        Text(EditorView.time(clock.compTime))
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
    }
}

/// The instant still frame shown on top of the paused video while you edit.
struct StillOverlay: View {
    @ObservedObject var still: StillPreview
    var body: some View {
        if still.visible, let image = still.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}
