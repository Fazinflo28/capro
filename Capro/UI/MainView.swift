import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// The main window — wide layout:
/// left = settings sidebar, right = live preview of what will be recorded + the Record button.
struct MainView: View {
    @EnvironmentObject var state: AppState
    @State private var didMaximize = false
    @StateObject private var micTester = MicTester()
    @Environment(\.openWindow) private var openWindow
    private var isBusy: Bool { state.phase != .idle }

    var body: some View {
        ZStack {
            BrandBackground()
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 390)
                Rectangle().fill(.white.opacity(0.07)).frame(width: 1)
                stage
            }
        }
        .frame(minWidth: 1100, minHeight: 700)
        .preferredColorScheme(.dark)
        .onAppear {
            state.refreshPermissions()
            state.refreshDevices()
            Task { await state.refreshSources() }
            maximizeOnce()
            Task { await state.resumeCameraIfWanted() }
            state.openEditor = { folder in openWindow(id: "editor", value: folder) }
        }
        .onDisappear {
            Task { await state.screenPreview.stop() }
            state.pauseCamera()          // window closed: camera off
        }
        .onChange(of: state.selectedDisplayID) { _, _ in state.refreshPreview() }
        .onChange(of: state.selectedMicID) { _, newID in
            // Picked another mic: test that one (or forget the old result).
            if micTester.isRunning { micTester.start(device: state.microphones.first { $0.uniqueID == newID }) }
            else { micTester.clearResult() }
        }
        .onChange(of: state.selectedWindowID) { _, _ in state.refreshPreview() }
    }

    /// Opens big (fills the screen, horizontal) the first time.
    private func maximizeOnce() {
        guard !didMaximize else { return }
        didMaximize = true
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }),
                  let screen = window.screen ?? NSScreen.main else { return }
            window.setFrame(screen.visibleFrame, display: true, animate: true)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                TrialBanner()
                if let crash = state.crashReport {
                    VStack(alignment: .leading, spacing: 8) {
                        MessageBanner(text: "Capro closed unexpectedly on \(CrashReporter.reportDateText(crash)). The reason was saved — open the report and send it to Claude so it can be fixed.",
                                      isError: true) {
                            CrashReporter.markSeen()
                            state.crashReport = nil
                        }
                        HStack {
                            Button {
                                NSWorkspace.shared.open(crash)
                                CrashReporter.markSeen()
                                state.crashReport = nil
                            } label: { Label("Open crash report", systemImage: "doc.text.magnifyingglass") }
                            Button { NSWorkspace.shared.activateFileViewerSelecting([crash]) } label: { Label("Show in Finder", systemImage: "folder") }
                        }
                        .controlSize(.small)
                    }
                }
                if let error = state.errorMessage {
                    MessageBanner(text: error, isError: true) { state.errorMessage = nil }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let info = state.infoMessage {
                    MessageBanner(text: info, isError: false) { state.infoMessage = nil }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if !state.allRequiredPermissionsOK {
                    PermissionsView()
                }
                sourceCard.disabled(isBusy)
                cameraCard.disabled(isBusy)
                audioCard.disabled(isBusy)
                lastRecordingCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 38)
            .padding(.bottom, 18)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.errorMessage)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.infoMessage)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.cameraEnabled)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: state.micEnabled)
        }
        .scrollIndicators(.never)
        .background(Theme.ink.opacity(0.35))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Capro").font(Theme.logo(22)).tracking(-0.3)
                    Text(AppInfo.version).font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.white.opacity(0.06), in: Capsule())
                }
                Text("Studio-quality screen recordings").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { openWindow(id: "library") } label: {
                Label("Library", systemImage: "square.grid.2x2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.accentSoft, in: Capsule())
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(PressableStyle())
            .help("All your recordings (⌘L)")
            SettingsLink {
                Image(systemName: "gearshape.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 15))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Settings (⌘,)")
        }
    }

    // MARK: Source

    private var sourceCard: some View {
        Card("Record", systemImage: "record.circle") {
            HStack(spacing: 10) {
                SelectTile(title: "Full Screen", subtitle: "Whole display",
                           isSelected: state.sourceKind == .display,
                           action: { state.sourceKind = .display }) {
                    Image(systemName: "display")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 24, weight: .regular))
                }
                SelectTile(title: "Window", subtitle: "One app window",
                           isSelected: state.sourceKind == .window,
                           action: { state.sourceKind = .window }) {
                    Image(systemName: "macwindow")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 24, weight: .regular))
                }
            }

            HStack(spacing: 8) {
                if state.sourceKind == .display {
                    Picker("", selection: $state.selectedDisplayID) {
                        ForEach(state.displays, id: \.displayID) { display in
                            Label(AppState.displayName(display), systemImage: "display")
                                .tag(Optional(display.displayID))
                        }
                    }
                    .labelsHidden()
                } else {
                    Picker("", selection: $state.selectedWindowID) {
                        ForEach(state.windows, id: \.windowID) { window in
                            Label {
                                Text(AppState.windowName(window))
                            } icon: {
                                if let icon = AppState.appIcon(for: window) { Image(nsImage: icon) }
                            }
                            .tag(Optional(window.windowID))
                        }
                    }
                    .labelsHidden()
                }
                Button { Task { await state.refreshSources() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh the list")
            }
        }
    }

    // MARK: Camera

    private var cameraCard: some View {
        Card("Camera", systemImage: "video.fill", accessory: {
            Toggle("", isOn: Binding(get: { state.cameraEnabled },
                                     set: { on in Task { await state.setCameraEnabled(on) } }))
                .toggleStyle(.switch).labelsHidden().tint(Theme.violet)
        }) {
            if state.cameraEnabled {
                Row("Camera", icon: "web.camera", tint: Theme.indigo) {
                    HStack(spacing: 6) {
                        Picker("", selection: $state.selectedCameraID) {
                            Label("Default", systemImage: "video").tag(String?.none)
                            ForEach(state.cameras, id: \.uniqueID) { cam in
                                Label(cam.localizedName, systemImage: CameraManager.icon(for: cam))
                                    .tag(Optional(cam.uniqueID))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 170)
                        .onChange(of: state.selectedCameraID) { _, _ in
                            Task { await state.cameraSelectionChanged() }
                        }
                        Button { state.refreshDevices() } label: { Image(systemName: "arrow.clockwise") }
                            .help("Look for cameras again")
                    }
                }
                if let cam = state.cameras.first(where: { $0.uniqueID == state.selectedCameraID }) {
                    Label(CameraManager.subtitle(for: cam), systemImage: CameraManager.icon(for: cam))
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("Use your DJI camera or iPhone") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("DJI Osmo Action: connect with a USB-C data cable, choose Webcam (UVC) on the camera, then pick it above.",
                              systemImage: "camera")
                        Label("iPhone: same Apple ID as this Mac, Wi-Fi and Bluetooth on (or plug in with a cable). Hold it still in landscape — it appears in the list above.",
                              systemImage: "iphone")
                        Label("Not showing? Click ↻, try another cable, or update the camera's firmware.",
                              systemImage: "questionmark.circle")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .font(.system(size: 11.5))
                .tint(Theme.accent)

                HStack(spacing: 8) {
                    ForEach(CameraShape.allCases) { shape in
                        SelectTile(title: shape.label, isSelected: state.cameraShape == shape,
                                   action: { state.cameraShape = shape }) {
                            CameraShapeGlyph(shape: shape)
                        }
                    }
                }

                Row("Size", icon: "arrow.up.left.and.arrow.down.right", tint: Theme.magenta) {
                    Picker("", selection: $state.cameraSize) {
                        ForEach(CameraSize.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }
                Row("Mirror", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", tint: Theme.indigo) {
                    Toggle("", isOn: $state.cameraMirrored).toggleStyle(.switch).labelsHidden().tint(Theme.violet)
                }
                Row("Outline", icon: "circle.dashed", tint: Theme.indigo) {
                    Toggle("", isOn: $state.cameraOutline).toggleStyle(.switch).labelsHidden().tint(Theme.violet)
                }
                .help("The thin white line around the camera bubble")
                if state.cameraResting {
                    HStack(spacing: 8) {
                        Image(systemName: "video.slash").foregroundStyle(.secondary)
                        Text("Camera is off to save power. It turns on by itself when you record.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Show camera") { Task { await state.wakeCamera() } }
                            .controlSize(.small)
                    }
                }
            } else {
                Text("Add your face in a bubble, like Loom. You'll see it in the preview →")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Audio

    private var audioCard: some View {
        Card("Audio", systemImage: "waveform") {
            Row("Microphone", icon: "mic.fill", tint: Theme.magenta) {
                Toggle("", isOn: $state.micEnabled).toggleStyle(.switch).labelsHidden().tint(Theme.violet)
            }
            if state.micEnabled {
                HStack(spacing: 8) {
                    MicLevelBar(level: micTester.level, active: micTester.isRunning)
                    Button {
                        if micTester.isRunning { micTester.stop() }
                        else { micTester.start(device: state.microphones.first { $0.uniqueID == state.selectedMicID }) }
                    } label: {
                        Label(micTester.isRunning ? "Stop" : "Test", systemImage: micTester.isRunning ? "stop.fill" : "waveform")
                    }
                    .controlSize(.small)
                    .disabled(isBusy)
                }
                if micTester.isRunning {
                    Text(micTester.heardSomething ? "✓ \(micTester.testedName) hears you."
                                                  : "Testing \(micTester.testedName)… say something, the bar should move.")
                        .font(.caption).foregroundStyle(micTester.heardSomething ? Theme.accent : .secondary)
                } else if let result = micTester.result {
                    MicTestResultText(result: result)
                }
                Picker("", selection: $state.selectedMicID) {
                    Label("System default", systemImage: "mic")
                        .tag(String?.none)
                    ForEach(state.microphones, id: \.uniqueID) { device in
                        Label(device.localizedName, systemImage: "mic").tag(Optional(device.uniqueID))
                    }
                }
                .labelsHidden()
            }
            Divider().opacity(0.35)
            Row("Mac sound", icon: "speaker.wave.2.fill", tint: Theme.indigo) {
                Toggle("", isOn: $state.systemAudioEnabled).toggleStyle(.switch).labelsHidden().tint(Theme.violet)
            }
            Divider().opacity(0.35)
            Row("Listen on", icon: "headphones", tint: Theme.violet) {
                Menu {
                    ForEach(state.outputDevices) { device in
                        Button {
                            state.selectOutput(device.id)
                        } label: {
                            Label(device.name, systemImage: device.id == state.selectedOutputID ? "checkmark" : device.symbol)
                        }
                    }
                    Divider()
                    Button { state.refreshDevices() } label: { Label("Refresh devices", systemImage: "arrow.clockwise") }
                } label: {
                    let current = state.outputDevices.first { $0.id == state.selectedOutputID }
                    Label(current?.name ?? "Choose…", systemImage: current?.symbol ?? "speaker.wave.2")
                }
                .frame(maxWidth: 190)
            }
        }
    }

    // MARK: Last recording

    @ViewBuilder
    private var lastRecordingCard: some View {
        if let folder = state.lastProjectFolder {
            Card("Last recording", systemImage: "film.stack") {
                Text(folder.lastPathComponent).font(.system(size: 12.5, weight: .medium))
                Button { openWindow(id: "editor", value: folder) } label: {
                    Label("Open in Editor", systemImage: "wand.and.stars")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(LinearGradient(colors: [Theme.indigo, Theme.violet], startPoint: .leading, endPoint: .trailing),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                HStack(spacing: 8) {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([folder]) } label: {
                        Label("Finder", systemImage: "folder")
                    }
                    Button { NSWorkspace.shared.open(folder.appendingPathComponent(ProjectStore.rawVideoName)) } label: {
                        Label("Screen", systemImage: "play.rectangle")
                    }
                    let cam = folder.appendingPathComponent(ProjectStore.cameraVideoName)
                    if FileManager.default.fileExists(atPath: cam.path) {
                        Button { NSWorkspace.shared.open(cam) } label: { Label("Camera", systemImage: "person.crop.square") }
                    }
                    let log = folder.appendingPathComponent(ProjectStore.errorLogName)
                    if FileManager.default.fileExists(atPath: log.path) {
                        Button { NSWorkspace.shared.open(log) } label: { Label("Log", systemImage: "exclamationmark.triangle") }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Stage (preview + record)

    private var stage: some View {
        VStack(spacing: 18) {
            stageToolbar
            PreviewStage()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            recordBar
        }
        .padding(.horizontal, 28)
        .padding(.top, 30)
        .padding(.bottom, 24)
    }

    private var stageToolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(state.previewMessage == nil ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(state.previewMessage == nil ? "Live preview" : "Preview off")
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.white.opacity(0.07), in: Capsule())

            if let picked = state.currentSource() {
                Label(picked.name, systemImage: state.sourceKind == .display ? "display" : "macwindow")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Picker("", selection: $state.previewMode) {
                Label("Raw", systemImage: "rectangle").tag(AppState.PreviewMode.raw)
                Label("Studio", systemImage: "sparkles.rectangle.stack").tag(AppState.PreviewMode.studio)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
            .help("Studio previews the finished look: your screen on the purple background")
        }
    }

    private var recordBar: some View {
        VStack(spacing: 8) {
            if state.phase == .recording {
                HStack(spacing: 14) {
                    Circle().fill(state.isPaused ? Color.orange : Theme.recordRed).frame(width: 10, height: 10)
                    Text(state.elapsedText).font(.system(size: 22, weight: .semibold, design: .monospaced))
                    Button { state.togglePause() } label: {
                        Label(state.isPaused ? "Resume" : "Pause", systemImage: state.isPaused ? "play.fill" : "pause.fill")
                    }
                    .controlSize(.large)
                    Button { Task { await state.stopRecording() } } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.recordRed)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(LinearGradient(colors: [Color(white: 0.12).opacity(0.92), Color(white: 0.05).opacity(0.95)], startPoint: .top, endPoint: .bottom), in: Capsule())
            } else {
                Button {
                    Task { await state.toggleRecording() }
                } label: {
                    HStack(spacing: 12) {
                        if state.phase == .idle {
                            Circle()
                                .fill(Theme.recordRed)
                                .frame(width: 12, height: 12)
                        } else {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(state.phase == .idle ? "Start Recording" : (state.phase == .starting ? "Starting…" : "Saving…"))
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .frame(width: 300)
                    .padding(.vertical, 15)
                    .background(
                        ZStack {
                            Capsule().fill(Theme.accent)
                        }
                    )
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [Theme.lilac.opacity(0.6), Theme.violet.opacity(0.2)],
                                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .foregroundStyle(.white)
                }
                .buttonStyle(PressableStyle())
                .disabled(state.phase != .idle)
            }
            HStack(spacing: 14) {
                Label("⌘⇧2 start / stop", systemImage: "keyboard")
                Label("⌘⇧1 pause / resume", systemImage: "pause.circle")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// A red (error) or green (info) box with a close button.
struct MessageBanner: View {
    let text: String
    let isError: Bool
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.octagon.fill" : "checkmark.seal.fill")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isError ? Theme.recordRed : .green)
            Text(text)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background((isError ? Theme.recordRed : Color.green).opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder((isError ? Theme.recordRed : Color.green).opacity(0.35)))
    }
}

/// Simple horizontal level meter (one purple, no glow).
struct MicTestResultText: View {
    let result: MicTester.Result
    var body: some View {
        switch result {
        case .heard(let name):
            Label("\(name) works — Capro hears you.", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(Theme.accent)
        case .silent(let name):
            Label("\(name) is connected but only sent silence. Check it isn't muted, turn its gain up, or pick another mic.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        case .nothing(let name):
            Label("No sound came from \(name). Unplug and replug it, close other apps using it, or pick another mic.",
                  systemImage: "xmark.octagon.fill")
                .font(.caption).foregroundStyle(.red)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .font(.caption).foregroundStyle(.red)
        }
    }
}

struct MicLevelBar: View {
    let level: Double
    let active: Bool
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(Theme.accent)
                    .frame(width: max(0, geo.size.width * CGFloat(active ? level : 0)))
                    .animation(.linear(duration: 0.08), value: level)
            }
        }
        .frame(height: 6)
    }
}
