import AppKit
@preconcurrency import AVFoundation
import CoreAudio
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Holds everything the screens show, and runs Start / Pause / Stop.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    static let maxRecordingSeconds: TimeInterval = 5 * 60 * 60   // safety limit: 5 hours of recorded time (pauses not counted)

    enum Phase: Equatable { case idle, starting, recording, finishing }

    @Published var phase: Phase = .idle
    @Published var isPaused = false

    // What to record
    @Published var sourceKind: SourceKind = .display {
        didSet { Prefs.set(sourceKind.rawValue, .sourceKind); refreshPreview() }
    }
    @Published var displays: [SCDisplay] = []
    @Published var windows: [SCWindow] = []
    @Published var selectedDisplayID: CGDirectDisplayID?
    @Published var selectedWindowID: CGWindowID?

    // Microphone + Mac audio + listening device
    @Published var micEnabled = true { didSet { Prefs.set(micEnabled, .micEnabled) } }
    @Published var microphones: [AVCaptureDevice] = []
    @Published var selectedMicID: String? { didSet { Prefs.set(selectedMicID, .micID) } }
    @Published var systemAudioEnabled = false { didSet { Prefs.set(systemAudioEnabled, .systemAudio) } }
    @Published var outputDevices: [AudioOutputDevice] = []
    @Published var selectedOutputID: AudioDeviceID?

    // Camera
    @Published var cameraEnabled = false { didSet { Prefs.set(cameraEnabled, .cameraOn) } }
    @Published var cameras: [AVCaptureDevice] = []
    @Published var selectedCameraID: String? { didSet { Prefs.set(selectedCameraID, .cameraID) } }
    @Published var cameraShape: CameraShape = .circle { didSet { Prefs.set(cameraShape.rawValue, .cameraShape); updateBubble() } }
    @Published var cameraSize: CameraSize = .medium { didSet { Prefs.set(cameraSize.rawValue, .cameraSize); updateBubble() } }
    @Published var cameraMirrored = true { didSet { Prefs.set(cameraMirrored, .cameraMirrored); updateBubble() } }
    /// The thin white line around the camera bubble (on screen and in the video).
    @Published var cameraOutline = false { didSet { Prefs.set(cameraOutline, .cameraOutline); updateBubble() } }
    /// Show the floating camera bubble while recording (the camera is recorded either way).
    @Published var showBubbleWhileRecording = true { didSet { Prefs.set(showBubbleWhileRecording, .showBubbleRecording) } }

    // Live preview
    enum PreviewMode: String { case raw, studio }
    @Published var previewMode: PreviewMode = .studio { didSet { Prefs.set(previewMode.rawValue, .previewMode) } }
    @Published var previewAspect: CGFloat = 16.0 / 10.0
    @Published var previewSourceFrame: CGRect = .zero
    @Published var previewMessage: String? = "Starting preview…"
    @Published var bubbleFrame: CGRect?
    let screenPreview = ScreenPreview()
    private var previewTask: Task<Void, Never>?

    // Preferences
    @Published var hideWindowWhileRecording = true { didSet { Prefs.set(hideWindowWhileRecording, .hideWindow) } }
    /// "Lighter recording": 30 fps + standard resolution. Best for long recordings or older Macs.
    @Published var lightRecording = false { didSet { Prefs.set(lightRecording, .lightRecording) } }
    @Published var saveFolder: URL = ProjectStore.rootFolder

    // Permissions
    @Published var screenGranted = false
    @Published var micPermission: PermissionState = .notAsked
    @Published var cameraPermission: PermissionState = .notAsked
    @Published var accessibilityGranted = false

    // Live info
    @Published var elapsed: TimeInterval = 0
    @Published var stats = RecordingStats()
    /// Live microphone level while recording (0…1), shown on the recording pill. -1 = the mic stopped.
    @Published private(set) var micLiveLevel: Double = 0
    /// The microphone used for the current recording (shown on the pill).
    @Published private(set) var recordingMicName: String?
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var lastProjectFolder: URL?
    @Published var crashReport: URL? = CrashReporter.newReport()

    /// Set by the main window; opens a project in the editor.
    var openEditor: ((URL) -> Void)?
    private var editorToOpen: URL?

    private var session: RecordingSession?
    private var timeline = RecordingTimeline()
    private var mouseLogger = MouseEventLogger()
    private var currentFolder: URL?
    private var currentProject: ProjectFile?
    private var startDate: Date?
    private var pausedTotal: TimeInterval = 0
    private var pauseBegan: Date?
    private var clockTimer: Timer?
    /// Keeps the Mac awake (no display/system sleep, no App Nap) while recording. Without it a long recording
    /// where you only talk (no mouse or keyboard) let the display sleep and macOS throttle Capro's timers.
    private var recordingActivity: NSObjectProtocol?
    private var recordHotKey: HotKey?
    private var pauseHotKey: HotKey?
    private var pendingFatal: Error?
    private var hiddenWindows: [NSWindow] = []
    private var activationObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var keyWindowObserver: NSObjectProtocol?

    private init() {
        // Restore last-used choices
        if let raw = Prefs.string(.sourceKind), let kind = SourceKind(rawValue: raw) { sourceKind = kind }
        micEnabled = Prefs.bool(.micEnabled, default: true)
        selectedMicID = Prefs.string(.micID)
        systemAudioEnabled = Prefs.bool(.systemAudio, default: false)
        selectedCameraID = Prefs.string(.cameraID)
        if let raw = Prefs.string(.cameraShape), let shape = CameraShape(rawValue: raw) { cameraShape = shape }
        if let raw = Prefs.string(.cameraSize), let size = CameraSize(rawValue: raw) { cameraSize = size }
        cameraMirrored = Prefs.bool(.cameraMirrored, default: true)
        cameraOutline = Prefs.bool(.cameraOutline, default: false)
        showBubbleWhileRecording = Prefs.bool(.showBubbleRecording, default: true)
        hideWindowWhileRecording = Prefs.bool(.hideWindow, default: true)
        lightRecording = Prefs.bool(.lightRecording, default: false)
        cameraEnabled = Prefs.bool(.cameraOn, default: false)
        if let raw = Prefs.string(.previewMode), let mode = PreviewMode(rawValue: raw) { previewMode = mode }

        refreshPermissions()
        refreshDevices()

        recordHotKey = HotKey.commandShift2 { [weak self] in
            Task { @MainActor in await self?.toggleRecording() }
        }
        pauseHotKey = HotKey.commandShift1 { [weak self] in
            Task { @MainActor in self?.togglePause() }
        }
        if recordHotKey == nil {
            report("The shortcut ⌘⇧2 could not be registered (another app may be using it). The Record button still works.", folder: nil)
        }

        CameraBubbleController.shared.onFrameChange = { [weak self] frame in
            guard let self else { return }
            self.bubbleFrame = frame
            if self.phase == .recording { self.mouseLogger.recordBubble(frame) }
        }

        // Plugging in a mic, camera or headphones? Refresh lists whenever the app comes to the front.
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                CameraManager.shared.feedsWindowPreview = self?.hiddenWindows.isEmpty ?? true
                // Only when the RECORDER is in front — not when you come back to the editor (the recorder window
                // is often still open behind it, which used to switch the camera bubble on over the editor).
                if let self, self.recorderWindowInFront { await self.resumeCameraIfWanted() }
                self?.refreshPermissions()
                self?.refreshDevices()
                self?.refreshPreview()
            }
        }
        // The camera (and its floating bubble) only runs while the recorder window is the one you're using.
        // Switching to the editor, library or settings turns it off; going back to the recorder turns it on again.
        keyWindowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                                   object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow, !(window is NSPanel) else { return }
            Task { @MainActor in
                guard let self, self.phase == .idle else { return }
                if Self.isRecorderWindow(window) {
                    await self.resumeCameraIfWanted()
                } else {
                    self.pauseCamera()
                }
            }
        }
        // Save power: the live preview only runs while Capro is the front app.
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                CameraManager.shared.feedsWindowPreview = false
                guard self.phase == .idle else { return }
                self.pauseCamera()
                self.previewTask?.cancel()
                await self.screenPreview.stop()
                self.previewMessage = "Preview paused while Capro is in the background."
            }
        }
        // Cameras and mics plugged in / unplugged (DJI in webcam mode, iPhone, USB mics…): update the lists right away.
        for name in ["AVCaptureDeviceWasConnectedNotification", "AVCaptureDeviceWasDisconnectedNotification"] {
            deviceObservers.append(NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil,
                                                                          queue: .main) { [weak self] note in
                let deviceName = (note.object as? AVCaptureDevice)?.localizedName ?? "A device"
                let connected = name.contains("WasConnected")
                Task { @MainActor in self?.deviceChanged(name: deviceName, connected: connected) }
            })
        }
        Task { await refreshSources() }
    }

    private var deviceObservers: [NSObjectProtocol] = []
    /// True while the camera is actually running (green light on).
    @Published private(set) var cameraHardwareOn = false
    /// After a recording the camera stays OFF (even when the recorder window comes back),
    /// until you click "Show camera", change the camera, or start the next recording.
    @Published private(set) var cameraResting = false

    private func deviceChanged(name: String, connected: Bool) {
        let previousCameraID = selectedCameraID
        let hadCamera = cameras.contains { $0.uniqueID == previousCameraID }
        refreshDevices()
        ErrorLog.shared.note("\(name) \(connected ? "connected" : "disconnected")")
        if connected {
            infoMessage = "\(name) connected — you can pick it in the camera or microphone list."
        } else if cameraEnabled, hadCamera, !cameras.contains(where: { $0.uniqueID == previousCameraID }), phase == .idle {
            report("\(name) was disconnected. Pick another camera or plug it back in.", folder: nil)
        }
    }

    // MARK: - Text for the screens

    var elapsedText: String {
        let total = Int(elapsed)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    var allRequiredPermissionsOK: Bool {
        screenGranted
            && (!micEnabled || micPermission == .granted)
            && (!cameraEnabled || cameraPermission == .granted)
            && accessibilityGranted
    }

    static func displayName(_ display: SCDisplay) -> String {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
        }
        let name = screen?.localizedName ?? "Display \(display.displayID)"
        return "\(name) (\(display.width)×\(display.height))"
    }

    static func windowName(_ window: SCWindow) -> String {
        let app = window.owningApplication?.applicationName ?? "App"
        let title = window.title ?? ""
        return title.isEmpty ? app : "\(app) — \(title)"
    }

    private static var iconCache: [pid_t: NSImage] = [:]

    static func appIcon(for window: SCWindow) -> NSImage? {
        guard let pid = window.owningApplication?.processID else { return nil }
        if let cached = iconCache[pid] { return cached }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        if let icon {
            icon.size = NSSize(width: 16, height: 16)
            iconCache[pid] = icon
        }
        return icon
    }

    // MARK: - Refreshing

    func refreshPermissions() {
        screenGranted = Permissions.screenRecording
        micPermission = Permissions.microphone
        cameraPermission = Permissions.camera
        accessibilityGranted = Permissions.accessibility
    }

    func refreshDevices() {
        microphones = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                       mediaType: .audio,
                                                       position: .unspecified).devices
        if let id = selectedMicID, !microphones.contains(where: { $0.uniqueID == id }) { selectedMicID = nil }

        cameras = CameraManager.availableCameras()
        if let id = selectedCameraID, !cameras.contains(where: { $0.uniqueID == id }) { selectedCameraID = nil }

        outputDevices = AudioDevices.outputDevices()
        selectedOutputID = AudioDevices.defaultOutputID()
    }

    func refreshSources(updatePreview: Bool = true) async {
        refreshPermissions()
        guard screenGranted else {
            displays = []
            windows = []
            if updatePreview { refreshPreview() }
            return
        }
        do {
            let content = try await withTimeout(seconds: 10, what: "Listing screens and windows") {
                try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            }
            let myBundle = Bundle.main.bundleIdentifier
            displays = content.displays
            windows = content.windows
                .filter { w in
                    w.windowLayer == 0
                        && w.frame.width >= 120 && w.frame.height >= 80
                        && w.owningApplication != nil
                        && w.owningApplication?.bundleIdentifier != myBundle
                }
                .sorted { Self.windowName($0).localizedCaseInsensitiveCompare(Self.windowName($1)) == .orderedAscending }

            if selectedDisplayID == nil || !displays.contains(where: { $0.displayID == selectedDisplayID }) {
                selectedDisplayID = displays.first?.displayID
            }
            if selectedWindowID == nil || !windows.contains(where: { $0.windowID == selectedWindowID }) {
                selectedWindowID = windows.first?.windowID
            }
        } catch {
            report("Could not list your screens and windows: \(error.localizedDescription)", folder: nil)
        }
        if updatePreview { refreshPreview() }
    }

    // MARK: - Live preview

    /// The display or window currently selected in the sidebar.
    func currentSource() -> (source: CaptureSource, name: String)? {
        switch sourceKind {
        case .display:
            guard let display = displays.first(where: { $0.displayID == selectedDisplayID }) ?? displays.first else { return nil }
            return (.display(display), Self.displayName(display))
        case .window:
            guard let window = windows.first(where: { $0.windowID == selectedWindowID }) else { return nil }
            return (.window(window), Self.windowName(window))
        }
    }

    /// (Re)starts the live preview for the current selection. Safe to call often.
    func refreshPreview() {
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            guard phase == .idle else { return }
            guard screenGranted else {
                previewMessage = "Turn on Screen Recording to see a live preview."
                await screenPreview.stop()
                return
            }
            guard let picked = currentSource() else {
                previewMessage = sourceKind == .window ? "Pick a window to preview." : "No display found."
                await screenPreview.stop()
                return
            }
            do {
                let info = try await screenPreview.start(source: picked.source)
                previewAspect = info.aspect
                previewSourceFrame = info.frame
                previewMessage = nil
            } catch is CancellationError {
                // A newer preview request replaced this one.
            } catch {
                previewMessage = "Live preview unavailable: \(error.localizedDescription)"
                ErrorLog.shared.log("Preview: \(error.localizedDescription)", projectFolder: nil)
            }
        }
    }

    /// The camera bubble's rectangle inside the preview (0…1), or nil if it's not over the recorded area.
    var bubbleInPreview: CGRect? {
        guard let b = bubbleFrame, previewSourceFrame.width > 0, previewSourceFrame.height > 0 else { return nil }
        let f = previewSourceFrame
        let r = CGRect(x: (b.minX - f.minX) / f.width, y: (b.minY - f.minY) / f.height,
                       width: b.width / f.width, height: b.height / f.height)
        return r.intersects(CGRect(x: 0, y: 0, width: 1, height: 1)) ? r : nil
    }

    /// Drag in the preview → move the real bubble on screen. `origin` is 0…1 inside the preview.
    func moveBubble(toPreviewOrigin origin: CGPoint) {
        let f = previewSourceFrame
        guard f.width > 0 else { return }
        CameraBubbleController.shared.move(toCGOrigin: CGPoint(x: f.minX + origin.x * f.width,
                                                               y: f.minY + origin.y * f.height))
    }

    // MARK: - Output (listening) device

    func selectOutput(_ id: AudioDeviceID) {
        if AudioDevices.setDefaultOutput(id) {
            selectedOutputID = id
        } else {
            report("Could not switch the sound output to that device.", folder: nil)
            selectedOutputID = AudioDevices.defaultOutputID()
        }
    }

    // MARK: - Save location

    func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.message = "Choose where Capro saves your recordings"
        panel.directoryURL = saveFolder
        if panel.runModal() == .OK, let url = panel.url {
            ProjectStore.setRootFolder(url)
            saveFolder = ProjectStore.rootFolder
        }
    }

    func resetSaveFolder() {
        ProjectStore.setRootFolder(nil)
        saveFolder = ProjectStore.rootFolder
    }

    // MARK: - Camera

    func setCameraEnabled(_ on: Bool) async {
        guard on else {
            cameraStartID += 1
            cameraResting = false
            cameraEnabled = false
            cameraHardwareOn = false
            bubbleFrame = nil
            CameraBubbleController.shared.hide()
            CameraManager.shared.stop()
            return
        }
        refreshPermissions()
        if cameraPermission == .notAsked {
            _ = await Permissions.requestCamera()
            refreshPermissions()
        }
        guard cameraPermission == .granted else {
            report(Permissions.cameraHelp, folder: nil)
            cameraEnabled = false
            return
        }
        cameraResting = false
        guard let device = cameras.first(where: { $0.uniqueID == selectedCameraID }) ?? cameras.first else {
            report("No camera was found. Plug one in or connect your iPhone (Continuity Camera).", folder: nil)
            cameraEnabled = false
            return
        }
        do {
            cameraStartID += 1
            let myStart = cameraStartID
            try await CameraManager.shared.start(device: device)
            cameraEnabled = true
            // Something asked for the camera to go off while it was starting (window closed, recording ended…)
            if myStart != cameraStartID || cameraResting {
                CameraManager.shared.stop()
                return
            }
            cameraHardwareOn = true
            CameraBubbleController.shared.show(session: CameraManager.shared.session,
                                               shape: cameraShape, size: cameraSize, mirrored: cameraMirrored,
                                               outline: cameraOutline)
        } catch {
            report("Could not start the camera: \(error.localizedDescription)", folder: nil)
            cameraEnabled = false
        }
    }

    /// Turns the camera hardware off (green light off, bubble hidden) but keeps your Camera switch on.
    func pauseCamera() {
        guard phase == .idle || phase == .finishing, !preparingRecording else { return }
        cameraStartID += 1               // cancels a camera start that is still in progress
        let wasOn = cameraHardwareOn || CameraBubbleController.shared.isVisible || CameraManager.shared.session.isRunning
        cameraHardwareOn = false
        bubbleFrame = nil
        CameraBubbleController.shared.hide()
        CameraManager.shared.stop()
        if wasOn { ErrorLog.shared.note("Camera turned off (not recording)") }
    }

    /// "Show camera" button: turn the camera on again after a recording.
    func wakeCamera() async {
        cameraResting = false
        await setCameraEnabled(true)
    }

    private var cameraStartID = 0
    private var preparingRecording = false

    /// Turns the camera back on if your Camera switch is on (when you come back to the recorder).
    func resumeCameraIfWanted() async {
        guard cameraEnabled, !cameraHardwareOn, !cameraResting, phase == .idle else { return }
        await setCameraEnabled(true)
    }

    /// Is the recorder window on screen? (The camera only runs while you can see it, or while recording.)
    var recorderWindowVisible: Bool {
        NSApp.windows.contains { $0.isVisible && Self.isRecorderWindow($0) }
    }

    /// Is the recorder window the one in front (key window, or the front-most window while none is key yet)?
    var recorderWindowInFront: Bool {
        if let key = NSApp.keyWindow, !(key is NSPanel) { return Self.isRecorderWindow(key) }
        guard let front = NSApp.orderedWindows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return false }
        return Self.isRecorderWindow(front)
    }

    static func isRecorderWindow(_ window: NSWindow) -> Bool {
        window.title == "Capro" && !(window is NSPanel)
    }

    func cameraSelectionChanged() async {
        guard cameraEnabled else { return }
        // The camera list can change by itself (iPhone / USB cameras coming and going, the list refreshing when
        // Capro comes to the front). That must not switch the camera on while you're in the editor: only restart
        // it if it is already running, or if you changed it yourself in the recorder.
        guard cameraHardwareOn || recorderWindowInFront else { return }
        await setCameraEnabled(true)
    }

    private func updateBubble() {
        guard cameraEnabled else { return }
        CameraBubbleController.shared.update(shape: cameraShape, size: cameraSize, mirrored: cameraMirrored, outline: cameraOutline)
    }

    // MARK: - Recording

    func toggleRecording() async {
        switch phase {
        case .idle: await startRecording()
        case .recording: await stopRecording()
        case .starting, .finishing: break
        }
    }

    func togglePause() {
        guard phase == .recording, let session else { return }
        ErrorLog.shared.note(isPaused ? "Resume pressed" : "Pause pressed")
        if isPaused {
            session.resume()
            mouseLogger.forceNextSample()
            if let frame = CameraBubbleController.shared.frameInScreenPoints { mouseLogger.recordBubble(frame) }
            if let began = pauseBegan { pausedTotal += Date().timeIntervalSince(began) }
            pauseBegan = nil
            isPaused = false
        } else {
            session.pause()
            pauseBegan = Date()
            isPaused = true
        }
    }

    func startRecording() async {
        guard phase == .idle else { return }
        if Licensing.shared.isLocked {
            report("Your 7-day free trial has ended. Buy Capro once for \(Licensing.price) to keep recording.", folder: nil)
            Licensing.shared.openBuyPage()
            return
        }
        errorMessage = nil
        infoMessage = nil
        pendingFatal = nil

        ErrorLog.shared.note("Record pressed (source: \(sourceKind.rawValue), mic: \(micEnabled), Mac sound: \(systemAudioEnabled), camera: \(cameraEnabled))")
        // 1. Permissions
        refreshPermissions()
        guard screenGranted else {
            Permissions.requestScreenRecording()
            report(Permissions.screenRecordingHelp, folder: nil)
            return
        }
        if micEnabled {
            if micPermission == .notAsked {
                _ = await Permissions.requestMicrophone()
                refreshPermissions()
            }
            guard micPermission == .granted else {
                report(Permissions.microphoneHelp, folder: nil)
                return
            }
        }

        // 2. Source (and stop the live preview so all power goes to the recording)
        await refreshSources(updatePreview: false)
        await screenPreview.stop()
        let source: CaptureSource
        let sourceName: String
        switch sourceKind {
        case .display:
            guard let display = displays.first(where: { $0.displayID == selectedDisplayID }) ?? displays.first else {
                report("No display was found to record.", folder: nil)
                refreshPreview()
                return
            }
            source = .display(display)
            sourceName = Self.displayName(display)
        case .window:
            guard let window = windows.first(where: { $0.windowID == selectedWindowID }) else {
                report("Pick a window to record first (the window may have closed — press Refresh).", folder: nil)
                refreshPreview()
                return
            }
            source = .window(window)
            sourceName = Self.windowName(window)
        }

        // 3. Microphone
        var mic: AVCaptureDevice?
        if micEnabled {
            mic = microphones.first(where: { $0.uniqueID == selectedMicID }) ?? AVCaptureDevice.default(for: .audio)
            if mic == nil {
                report("No microphone was found. Plug one in, or switch the microphone off.", folder: nil)
                refreshPreview()
                return
            }
        }

        // 3b. Camera: if your switch is on but the camera is resting (e.g. ⌘⇧2 from another app), start it now
        if cameraEnabled {
            preparingRecording = true
            if !cameraHardwareOn { await setCameraEnabled(true) }
            // Make sure pictures are really arriving (a camera can be "on" but send nothing).
            if cameraEnabled {
                let gotPicture = await CameraManager.shared.waitForFrame(seconds: 4)
                ErrorLog.shared.note(gotPicture ? "Camera is sending pictures" : "Camera sent no picture within 4 s")
                if !gotPicture {
                    report("The camera is on but is not sending a picture (another app may be using it, or the cable/iPhone disconnected). Recording continues without the camera video.", folder: nil)
                }
            }
            preparingRecording = false
        }

        // 4. Project folder
        phase = .starting
        let folder: URL
        do {
            folder = try ProjectStore.makeNewProjectFolder()
        } catch {
            refreshPreview()
            report("Could not create the project folder in \(ProjectStore.rootFolder.path): \(error.localizedDescription). Check the save location in Settings.", folder: nil)
            phase = .idle
            return
        }

        // 5. Go
        timeline = RecordingTimeline()
        let request = RecordingRequest(source: source, microphone: mic,
                                       recordSystemAudio: systemAudioEnabled,
                                       recordCamera: cameraEnabled,
                                       fps: lightRecording ? 30 : 60,
                                       retina: !lightRecording,
                                       folder: folder, timeline: timeline)
        let session = RecordingSession(request: request)
        session.onFatalError = { [weak self] error in
            Task { @MainActor in self?.handleFatal(error) }
        }
        session.onUserStopped = { [weak self] in
            Task { @MainActor in await self?.stopRecording() }
        }
        session.onDiskFull = { [weak self] in
            Task { @MainActor in await self?.stopRecording() }
        }
        session.onStats = { [weak self] stats in
            Task { @MainActor in
                guard let self else { return }
                // The pill is always visible, so its mic light is always updated.
                let live = stats.micRecentPeak < 0 ? -1 : min(1, Double(stats.micRecentPeak) / 12_000)
                if abs(live - self.micLiveLevel) > 0.02 { self.micLiveLevel = live }
                guard !self.hideWindowWhileRecording else { return }   // nobody is looking: skip the redraw
                self.stats = stats
            }
        }
        recordingMicName = mic?.localizedName
        micLiveLevel = 0
        mouseLogger = MouseEventLogger()
        mouseLogger.start()
        if let frame = CameraBubbleController.shared.frameInScreenPoints { mouseLogger.recordBubble(frame) }
        stats = RecordingStats()

        ErrorLog.shared.note("Starting recording session in \(folder.lastPathComponent)")
        do {
            try await session.start()
            ErrorLog.shared.note("Recording session started")
        } catch {
            mouseLogger.stop()
            refreshPermissions()
            let message = screenGranted
                ? "Could not start recording: \(error.localizedDescription)"
                : Permissions.screenRecordingHelp
            report(message, folder: folder)
            lastProjectFolder = folder
            phase = .idle
            refreshPreview()
            return
        }

        self.session = session
        currentFolder = folder
        BusyFolders.add(folder)
        recordingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled, .latencyCritical],
            reason: "Capro is recording")
        startDate = Date()
        pausedTotal = 0
        pauseBegan = nil
        isPaused = false
        elapsed = 0
        phase = .recording
        RecordingControlsPanel.shared.show(state: self)
        if hideWindowWhileRecording { hideMainWindows() }
        if cameraEnabled && !showBubbleWhileRecording { CameraBubbleController.shared.hide() }

        var tracks: [String] = []
        if mic != nil { tracks.append("mic") }
        if systemAudioEnabled { tracks.append("system") }
        let project = ProjectFile(
            name: folder.lastPathComponent,
            createdAt: Date(),
            status: "recording",
            durationSeconds: 0,
            source: SourceInfo(kind: sourceKind,
                               name: sourceName,
                               frameInScreenPoints: CodableRect(session.captureFrame),
                               pixelsPerPoint: session.pixelsPerPoint),
            video: VideoInfo(file: ProjectStore.rawVideoName,
                             width: Int(session.videoSize.width),
                             height: Int(session.videoSize.height),
                             fps: lightRecording ? 30 : 60,
                             codec: "hevc",
                             hasMicAudio: mic != nil,
                             hasSystemAudio: systemAudioEnabled,
                             audioTracks: tracks))
        currentProject = project
        saveProject(project, in: folder)

        clockTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickClock() }
        }

        if let fatal = pendingFatal {
            await stopRecording(dueTo: fatal)
        }
    }

    func stopRecording(dueTo fatal: Error? = nil) async {
        guard phase == .recording, let session, let folder = currentFolder, var project = currentProject else { return }
        ErrorLog.shared.note("Stopping recording")
        phase = .finishing
        isPaused = false
        clockTimer?.invalidate()
        clockTimer = nil
        mouseLogger.stop()
        RecordingControlsPanel.shared.hide()

        let result = await session.stop()
        self.session = nil
        if let recordingActivity { ProcessInfo.processInfo.endActivity(recordingActivity) }
        recordingActivity = nil
        lastProjectFolder = folder

        switch result {
        case .success(let r):
            let events = mouseLogger.export(timeline: timeline,
                                            videoStartOutput: r.videoStartOutput,
                                            captureFrame: r.captureFrame,
                                            pixelsPerPoint: r.pixelsPerPoint,
                                            videoSize: r.videoSize)
            do {
                try ProjectStore.write(events, to: folder.appendingPathComponent(ProjectStore.eventsName))
            } catch {
                report("Could not save events.json: \(error.localizedDescription)", folder: folder)
            }

            project.status = fatal == nil ? "complete" : "stopped-early"
            project.durationSeconds = (r.durationSeconds * 100).rounded() / 100
            project.video.hasMicAudio = r.hasMic
            project.video.hasSystemAudio = r.hasSystemAudio
            project.video.audioTracks = r.audioTracks
            project.pauses = timeline.pauseMarks(relativeToOutputStart: r.videoStartOutput)
            project.notes = [
                "Frames written: \(r.stats.framesWritten) (\(r.stats.framesRepeated) repeated while the screen was still). Dropped: \(r.stats.framesDropped).",
                "Mouse: \(events.moves.count) positions, \(events.clicks.count) click events.",
                "Audio chunks — mic: \(r.stats.micBuffers), Mac audio: \(r.stats.systemAudioBuffers).",
            ]

            var info = "Saved \(Self.formatDuration(r.durationSeconds)) to \"\(folder.lastPathComponent)\"."
            switch r.camera {
            case .success(let cam):
                project.camera = CameraInfo(file: ProjectStore.cameraVideoName,
                                            deviceName: CameraManager.shared.currentDeviceName,
                                            width: cam.width, height: cam.height,
                                            startOffsetSeconds: ((cam.firstOutputSeconds - r.videoStartOutput) * 1000).rounded() / 1000,
                                            shape: cameraShape, size: cameraSize, mirrored: cameraMirrored,
                                            outline: cameraOutline)
                project.notes.append("Camera frames: \(cam.frames).")
            case .failure(let error):
                report("The camera video could not be saved: \(error.localizedDescription). The screen recording is fine.", folder: folder)
            case .none:
                break
            }
            if let fatal { project.notes.append("Stopped early: \(fatal.localizedDescription)") }
            saveProject(project, in: folder)

            if events.clicks.isEmpty && !accessibilityGranted {
                info += " No clicks were logged — if you did click, turn on Accessibility."
            }
            project.notes.append("Microphone: \(r.stats.micBuffers) chunks, \(r.stats.micDropped) dropped, loudest level \(r.stats.micPeak)/32767.")
            if micEnabled && (!r.hasMic || r.stats.micPeak < 40) {
                let message = "Your microphone recorded silence. Check: 1) System Settings → Privacy & Security → Microphone → turn Capro OFF and ON again; 2) System Settings → Sound → Input → the level moves when you talk; 3) In Xcode, set your Team (Signing & Capabilities) — otherwise macOS can silently block the mic after each rebuild. Use the Test button next to the microphone to check before recording."
                report(message, folder: folder)
            } else if r.stats.micDropped > 20 {
                ErrorLog.shared.log("Microphone: \(r.stats.micDropped) audio chunks were dropped because the Mac was busy. Try Settings → Recording quality → Lighter.", projectFolder: folder)
            }
            if systemAudioEnabled && !r.hasSystemAudio {
                info += " Note: no Mac sound was captured (maybe nothing was playing)."
            }
            if !r.warnings.isEmpty {
                project.notes.append(contentsOf: r.warnings)
                saveProject(project, in: folder)
                report(r.warnings.joined(separator: "\n"), folder: folder)
            }
            infoMessage = info
            editorToOpen = folder

        case .failure(let error):
            project.status = "failed"
            project.notes.append("Failed: \(error.localizedDescription)")
            saveProject(project, in: folder)
            report(error.localizedDescription, folder: folder)
        }

        if let fatal {
            let seconds = Int(elapsed)
            report("The recording stopped by itself after \(seconds) s because: \(fatal.localizedDescription)\n\nWhat was recorded up to that point was saved. The details are also in errors.log in the recording's folder.", folder: folder)
        }

        NotificationCenter.default.post(name: .caproLibraryChanged, object: nil)
        if let currentFolder { BusyFolders.remove(currentFolder) }
        currentFolder = nil
        currentProject = nil
        phase = .idle
        cameraResting = true     // recording done: camera light off, and it stays off
        pauseCamera()
        showMainWindows()
        refreshPreview()
        if let editorToOpen {
            self.editorToOpen = nil
            openEditor?(editorToOpen)
        }
    }

    private func handleFatal(_ error: Error) {
        ErrorLog.shared.log("Fatal: \(error.localizedDescription)", projectFolder: currentFolder)
        switch phase {
        case .starting: pendingFatal = error
        case .recording: Task { await stopRecording(dueTo: error) }
        default: break
        }
    }

    private func tickClock() {
        guard phase == .recording, let startDate else { return }
        let currentPause = pauseBegan.map { Date().timeIntervalSince($0) } ?? 0
        let newElapsed = max(0, Date().timeIntervalSince(startDate) - pausedTotal - currentPause)
        if Int(newElapsed) != Int(elapsed) { elapsed = newElapsed }       // redraw once per second, not 4×
        // The limit counts recorded time (pauses don't count). Stop the clock first so this fires only once.
        if newElapsed >= Self.maxRecordingSeconds {
            clockTimer?.invalidate()
            clockTimer = nil
            Task {
                await stopRecording()
                infoMessage = (infoMessage ?? "") + " (Stopped automatically at the \(Int(Self.maxRecordingSeconds / 3600))-hour limit.)"
            }
        }
    }

    // MARK: - Window hiding while recording

    private func hideMainWindows() {
        hiddenWindows = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
        hiddenWindows.forEach { $0.orderOut(nil) }
        // Nobody can see the in-window camera preview now: stop feeding it (a hidden layer kept queueing frames).
        if !hiddenWindows.isEmpty { CameraManager.shared.feedsWindowPreview = false }
    }

    private func showMainWindows() {
        hiddenWindows.forEach { $0.makeKeyAndOrderFront(nil) }
        if !hiddenWindows.isEmpty {
            CameraManager.shared.feedsWindowPreview = true
            NSApp.activate(ignoringOtherApps: true)
        }
        hiddenWindows = []
    }

    // MARK: - Helpers

    private func saveProject(_ project: ProjectFile, in folder: URL) {
        do {
            try ProjectStore.write(project, to: folder.appendingPathComponent(ProjectStore.projectName))
        } catch {
            report("Could not save project.json: \(error.localizedDescription)", folder: folder)
        }
    }

    /// Shows an error on screen AND writes it to the log file(s).
    func report(_ message: String, folder: URL?) {
        ErrorLog.shared.log(message, projectFolder: folder)
        if let existing = errorMessage, !existing.isEmpty, existing != message {
            errorMessage = existing + "\n\n" + message
        } else {
            errorMessage = message
        }
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 60 ? "\(total / 60) min \(total % 60) s" : "\(total) s"
    }
}

/// Remembers your last choices between launches.
enum Prefs {
    enum Key: String {
        case sourceKind, micEnabled, micID, systemAudio, cameraID, cameraShape, cameraSize, cameraMirrored, hideWindow, previewMode, lightRecording, cameraOn, cameraOutline, showBubbleRecording
    }
    static func set(_ value: Any?, _ key: Key) { UserDefaults.standard.set(value, forKey: "pref." + key.rawValue) }
    static func string(_ key: Key) -> String? { UserDefaults.standard.string(forKey: "pref." + key.rawValue) }
    static func bool(_ key: Key, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: "pref." + key.rawValue) as? Bool ?? value
    }
}
