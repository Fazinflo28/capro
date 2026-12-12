import AppKit
@preconcurrency import AVFoundation
import Combine
import CoreImage
import SwiftUI

enum EditorTab: String, CaseIterable, Identifiable {
    case background, cursor, camera, zoom, color, audio, transcript
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .background: return "photo.fill"
        case .cursor: return "cursorarrow"
        case .camera: return "video.fill"
        case .zoom: return "plus.magnifyingglass"
        case .audio: return "speaker.wave.2.fill"
        case .color: return "camera.filters"
        case .transcript: return "text.quote"
        }
    }
}

/// Current playback time. Kept separate from EditorModel so that, while playing, only the playhead
/// and time labels redraw (not the whole editor) — this is what keeps the editor light.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0        // seconds in raw.mov
    @Published var compTime: Double = 0    // seconds in the edited video (after cuts)
}

/// One piece of the recording between two split points.
struct ClipSegment: Identifiable, Equatable {
    let start: Double
    let end: Double
    let removed: Bool
    var id: Double { start }
    var duration: Double { end - start }
}

/// The part of the edit that undo/redo tracks.
struct EditState: Equatable {
    var settings: RenderSettings
    var zooms: [ZoomBlock]
}

/// One-click looks (the "Presets" menu).
struct LookPreset: Identifiable {
    let id: String
    let name: String
    let icon: String
    let apply: (inout RenderSettings) -> Void

    static let builtIn: [LookPreset] = [
        LookPreset(id: "glow", name: "Purple Glow", icon: "sparkles") { s in
            s.backgroundKind = .wallpaper; s.wallpaperID = "asset:Wallpaper"; s.backgroundBlur = 0
            s.padding = 0.07; s.cornerRadius = 0.022; s.shadow = 0.6
        },
        LookPreset(id: "aurora", name: "Aurora", icon: "moon.stars") { s in
            s.backgroundKind = .wallpaper; s.wallpaperID = "asset:WP-Aurora"; s.backgroundBlur = 0.15
            s.padding = 0.08; s.cornerRadius = 0.028; s.shadow = 0.7
        },
        LookPreset(id: "midnight", name: "Midnight", icon: "moon.fill") { s in
            s.backgroundKind = .color; s.colorHex = "#050309"; s.backgroundBlur = 0
            s.padding = 0.06; s.cornerRadius = 0.02; s.shadow = 0.4
        },
        LookPreset(id: "gradient", name: "Violet Gradient", icon: "circle.lefthalf.filled") { s in
            s.backgroundKind = .gradient; s.gradientIndex = 0
            s.padding = 0.08; s.cornerRadius = 0.025; s.shadow = 0.55
        },
        LookPreset(id: "minimal", name: "Edge to Edge", icon: "rectangle.expand.vertical") { s in
            s.padding = 0; s.cornerRadius = 0; s.shadow = 0
        },
    ]

    private static let defaultsKey = "editor.defaultLook"

    /// The look you saved with "Save Current Look as Default" (used for new recordings).
    static func savedDefault() -> RenderSettings? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(RenderSettings.self, from: data)
    }

    static func saveDefault(_ settings: RenderSettings) {
        var s = settings
        s.trimStart = 0
        s.trimEnd = nil
        s.editorInitialized = false
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }
}

@MainActor
final class EditorModel: ObservableObject {
    let id = UUID()
    let folder: URL

    @Published private(set) var project: ProjectFile?
    @Published var state = EditState(settings: RenderSettings(), zooms: []) {
        didSet { if state != oldValue { stateDidChange(from: oldValue) } }
    }
    @Published var tab: EditorTab = .background
    @Published var selectedZoomID: UUID? {
        didSet {
            if selectedZoomID != nil && selectedZoomID != oldValue { tab = .zoom }
            if selectedZoomID != nil { selectedClipID = nil }
        }
    }
    let clock = PlaybackClock()
    let still = StillPreview()
    var currentTime: Double { clock.time }                       // seconds in raw.mov
    @Published var selectedClipID: Double? {
        didSet { if selectedClipID != nil { selectedZoomID = nil } }
    }
    @Published private(set) var duration: Double = 0           // full raw.mov length
    @Published private(set) var isPlaying = false
    @Published private(set) var waveform: [Float] = []
    @Published private(set) var isLoading = true
    @Published var errorMessage: String?
    @Published private(set) var macWallpapers: [Wallpaper] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var timelineZoom: Double = 1
    // Voice enhancer / transcript (see EditorFeatures.swift)
    @Published var enhanceProgress: Double?
    @Published var transcript: TranscriptFile?
    @Published var transcriptProgress: Double?
    @Published var transcriptMessage: String?
    @Published var selectedWordIDs: Set<Int> = []
    var enhanceTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    var transcriptTask: Task<Void, Never>?
    var enhancedAudioAsset: AVURLAsset?
    @Published private(set) var previewAspect: CGFloat = 16.0 / 9.0
    @Published private(set) var hasCamera = false
    @Published private(set) var audioKinds: [String] = []

    let player = AVPlayer()
    let playerLayer: AVPlayerLayer

    private var events: EventsFile?
    private var composition: AVMutableComposition?
    private var audioParams: [(kind: String, params: AVMutableAudioMixInputParameters)] = []
    private var screenTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    private var pieces: [(range: CMTimeRange, sourceStart: Double)] = []
    private var cameraTrackID: CMPersistentTrackID?
    private var cameraSource: AVAssetTrack?
    private var cameraAsset: AVURLAsset?
    private var rawAsset: AVURLAsset?
    private var cameraSourceOffset = 0.0
    private var videoSize = CGSize(width: 1920, height: 1080)
    private var timeObserver: Any?
    private var statusCancellable: AnyCancellable?

    private var undoStack: [EditState] = []
    private var redoStack: [EditState] = []
    private var committed: EditState?
    private var applyingProgrammatically = false
    private var undoTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var rebuildTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    private var backgroundKey = ""
    private var backgroundCache = BackgroundCache()
    private var baseBackground = CIImage(color: CIColor.black).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    private var motionKey = ""
    private var motionZooms: [ZoomBlock] = []
    private var motion = MotionTrack.empty
    private var lastPreviewSize: CGSize = .zero

    var settings: RenderSettings {
        get { state.settings }
        set { state.settings = newValue }
    }
    var trimStart: Double { state.settings.trimStart }
    var trimEnd: Double { min(state.settings.trimEnd ?? duration, duration) }
    /// Length of the finished video (trim and deleted pieces removed).
    var trimmedDuration: Double { keptSegments.reduce(0) { $0 + $1.duration } }

    private struct SegmentInputs: Equatable {
        let a: Double, b: Double
        let splits: [Double]
        let removed: [ClipRange]
    }
    /// The cut list is used 30 times a second (playhead) and by every timeline piece; it is only worked out
    /// again when trim, splits or deleted pieces change (after transcript editing there can be hundreds).
    private var segmentCache: (inputs: SegmentInputs, all: [ClipSegment], kept: [ClipSegment])?

    private func cachedSegments() -> (all: [ClipSegment], kept: [ClipSegment]) {
        let a = trimStart, b = max(trimEnd, trimStart + 0.2)
        let inputs = SegmentInputs(a: a, b: b, splits: state.settings.splits, removed: state.settings.removedClips)
        if let cache = segmentCache, cache.inputs == inputs { return (cache.all, cache.kept) }
        var cuts: [Double] = []
        for c in inputs.splits.sorted() where c > a + 0.05 && c < b - 0.05 {
            if let last = cuts.last, c - last < 0.05 { continue }
            cuts.append(c)
        }
        let bounds = [a] + cuts + [b]
        let all = zip(bounds, bounds.dropFirst()).map { start, end in
            let mid = (start + end) / 2
            return ClipSegment(start: start, end: end, removed: inputs.removed.contains { $0.contains(mid) })
        }
        let kept = all.filter { !$0.removed }
        segmentCache = (inputs, all, kept)
        return (all, kept)
    }

    /// All pieces between the trim handles, split at every split point.
    var segments: [ClipSegment] { cachedSegments().all }
    var keptSegments: [ClipSegment] { cachedSegments().kept }
    var selectedClip: ClipSegment? { segments.first { $0.id == selectedClipID } }

    /// raw.mov time → edited-video time (a time inside a deleted piece jumps to the next kept piece).
    func compTime(forSource t: Double) -> Double {
        var acc = 0.0
        for seg in keptSegments {
            if t < seg.start { return acc }
            if t <= seg.end { return acc + (t - seg.start) }
            acc += seg.duration
        }
        return acc
    }

    /// Edited-video time → raw.mov time.
    func sourceTime(forComp c: Double) -> Double {
        var acc = 0.0
        let kept = keptSegments
        for seg in kept {
            if c <= acc + seg.duration { return seg.start + max(0, c - acc) }
            acc += seg.duration
        }
        return kept.last?.end ?? trimStart
    }
    var selectedZoom: ZoomBlock? { state.zooms.first { $0.id == selectedZoomID } }
    var projectName: String { folder.lastPathComponent }
    var sourceAspect: CGFloat { videoSize.width / max(videoSize.height, 1) }
    /// True when the screen fills the frame and follows the cursor (e.g. 9:16 videos).
    var fillsFrame: Bool { settings.screenFills(outputRatio: settings.aspect.ratio(source: Double(sourceAspect))) }
    var isVerticalOutput: Bool { RenderSettings.isPortrait(settings.aspect.ratio(source: Double(sourceAspect))) }

    /// One click: set the export format (aspect) for a platform.
    func useFormat(_ aspect: OutputAspect) {
        settings.aspect = aspect
    }

    /// True when every audio track is muted (or there is no audio).
    var allMuted: Bool {
        let hasMic = audioKinds.contains("mic"), hasSystem = audioKinds.contains("system")
        return (!hasMic || settings.micMuted) && (!hasSystem || settings.systemMuted)
    }

    /// The speaker button under the preview: mute or unmute everything.
    func toggleMuteAll() {
        let mute = !allMuted
        var s = settings
        s.micMuted = mute
        s.systemMuted = mute
        settings = s
    }

    func setBubbleShape(_ shape: BubbleShape) {
        settings.cameraAspect = shape.aspect
        settings.cameraRoundness = shape.roundness
    }

    private var markedBusy = false

    init(folder: URL) {
        self.folder = folder
        BusyFolders.add(folder)          // the Library won't move or trash it while it's open here
        markedBusy = true
        playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let c = max(0, time.seconds)
                self.clock.compTime = c
                self.clock.time = self.sourceTime(forComp: c)
            }
        }
        statusCancellable = player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] status in
            Task { @MainActor in
                self?.isPlaying = (status == .playing)
                if status == .playing { self?.still.hide() }
            }
        }
        Task { await load() }
    }

    func close() {
        if markedBusy { BusyFolders.remove(folder); markedBusy = false }
        // Stop background work: a 2-hour transcription or voice pass kept running (and holding this editor)
        // after the window closed, and raced a second run when the project was opened again.
        transcriptTask?.cancel()
        enhanceTask?.cancel()
        rebuildTask?.cancel()
        waveformTask?.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        saveNow()
        RenderState.shared.set(nil, for: id)
    }

    // MARK: - Loading

    private func load() async {
        ErrorLog.shared.note("Editor opening \(folder.lastPathComponent)")
        do {
            var project = try ProjectStore.read(ProjectFile.self, from: folder.appendingPathComponent(ProjectStore.projectName))
            let eventsURL = folder.appendingPathComponent(ProjectStore.eventsName)
            // events.json holds every mouse move (tens of MB for a 2-hour recording): read it off the main thread.
            let loadedEvents = await Task.detached(priority: .userInitiated) {
                try? ProjectStore.read(EventsFile.self, from: eventsURL)
            }.value
            let events = loadedEvents
                ?? EventsFile(videoWidth: project.video.width, videoHeight: project.video.height,
                              moves: [], clicks: [], cameraBubble: [])
            let raw = AVURLAsset(url: folder.appendingPathComponent(ProjectStore.rawVideoName))
            let length = try await withTimeout(seconds: 20, what: "Opening raw.mov") { try await raw.load(.duration) }
            duration = max(0.1, length.seconds)
            videoSize = CGSize(width: project.video.width, height: project.video.height)

            // First time this project is opened: apply your default look, camera from the recording, auto zooms.
            if !project.settings.editorInitialized {
                var s = LookPreset.savedDefault() ?? RenderSettings()
                if let cam = project.camera {
                    let shape = cam.shape.bubbleShape
                    s.cameraAspect = shape.aspect
                    s.cameraRoundness = shape.roundness
                    s.cameraSize = cam.size == .small ? 0.22 : (cam.size == .medium ? 0.30 : 0.40)
                    s.cameraMirror = cam.mirrored
                    s.cameraOutline = cam.outline ?? false
                    s.cameraDelay = CameraDelays.saved(for: cam.deviceName) ?? 0
                }
                s.editorInitialized = true
                if project.zooms.isEmpty && s.autoZoom {
                    project.zooms = MotionEngine.autoZooms(events: events, settings: s, duration: duration)
                }
                project.settings = s
            }
            // Projects made with older rules: re-detect auto zooms (keeps zooms you added) and use the softer glide.
            if project.settings.rulesVersion < 3 {
                if project.settings.aspect == .mac { project.settings.aspect = .auto }   // "Mac screen" = no side bars
                project.settings.zoomHold = RenderSettings().zoomHold
            }
            if project.settings.rulesVersion < 3 {
                let manual = project.zooms.filter { !$0.isAuto }
                let auto = MotionEngine.autoZooms(events: events, settings: project.settings, duration: duration)
                    .filter { a in !manual.contains { m in a.start < m.end && m.start < a.end } }
                project.zooms = (manual + auto).sorted { $0.start < $1.start }
                project.settings.cursorSmoothing = RenderSettings().cursorSmoothing
                project.settings.rulesVersion = 3
                ErrorLog.shared.note("Updated project to the new zoom and cursor rules")
            }
            self.project = project
            self.events = events
            hasCamera = project.camera != nil
            still.rawURL = folder.appendingPathComponent(ProjectStore.rawVideoName)
            if let cam = project.camera {
                still.cameraURL = folder.appendingPathComponent(cam.file)
                still.cameraOffset = cam.startOffsetSeconds
            }

            applyingProgrammatically = true
            state = EditState(settings: project.settings, zooms: project.zooms)
            applyingProgrammatically = false
            committed = state

            try await rebuildComposition()
            pushSnapshot()
            isLoading = false
            // "Enhance voice" / boost is on but its file is missing (made by an older Capro, or never finished):
            // make it again instead of silently playing the plain microphone.
            if let url = processedMicURL, !FileManager.default.fileExists(atPath: url.path), micTrackIndex != nil {
                startEnhancing()
            }
            saveNow()
            transcript = Transcriber.load(folder: folder)
            if transcript?.words.isEmpty ?? true { transcript = nil }
            // Automatic transcript: made in the background the first time a recording is opened.
            if transcript == nil && !audioKinds.isEmpty { makeTranscript() }

            let rawURL = folder.appendingPathComponent(ProjectStore.rawVideoName)
            // About 30 s per hour of sound is plenty even on a slow Mac (it was a flat 30 s: long recordings got no wave).
            let waveSeconds = max(30, duration / 120)
            waveformTask = Task {
                let peaks = (try? await withTimeout(seconds: waveSeconds, what: "Reading the sound wave") {
                    await Waveform.peaks(url: rawURL, buckets: 1600)
                }) ?? []
                self.waveform = peaks
            }
            Task.detached(priority: .utility) {
                let list = WallpaperLibrary.macOS()
                await MainActor.run { self.macWallpapers = list }
            }
        } catch {
            isLoading = false
            report("Could not open this project: \(error.localizedDescription)")
        }
    }

    /// Builds the playable video: trimmed screen + camera (in sync) + audio tracks.
    private func rebuildComposition() async throws {
        guard let project else { return }
        let raw = AVURLAsset(url: folder.appendingPathComponent(ProjectStore.rawVideoName))
        rawAsset = raw
        guard let screenTrack = try await raw.loadTracks(withMediaType: .video).first else {
            throw RecorderError.setup("raw.mov has no video.")
        }
        let audioTracks = try await raw.loadTracks(withMediaType: .audio)
        let natural = try await screenTrack.load(.naturalSize)
        // The screen video can end a moment before the sound; never ask for screen video that isn't there.
        let screenEnd = (try? await screenTrack.load(.timeRange))?.end.seconds ?? duration
        if natural.width > 0 { videoSize = natural }

        let comp = AVMutableComposition()
        guard let screen = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecorderError.setup("Could not prepare the video.")
        }
        screenTrackID = screen.trackID

        audioParams = []
        var kinds: [String] = []
        var audioPairs: [(source: AVAssetTrack, target: AVMutableCompositionTrack)] = []
        // "Enhance voice": use the processed microphone file instead of the raw mic track (same timing).
        var enhancedTrack: AVAssetTrack?
        if let name = AudioTools.processedName(enhance: state.settings.audioEnhance, boostDB: state.settings.audioBoostDB),
           case let enhancedURL = folder.appendingPathComponent(name),
           FileManager.default.fileExists(atPath: enhancedURL.path) {
            let enhanced = AVURLAsset(url: enhancedURL)
            enhancedAudioAsset = enhanced          // keep it alive (tracks only point weakly at their asset)
            enhancedTrack = try? await enhanced.loadTracks(withMediaType: .audio).first
        }
        for (index, track) in audioTracks.enumerated() {
            guard let a = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let kind = index < project.video.audioTracks.count ? project.video.audioTracks[index] : (index == 0 ? "mic" : "system")
            audioPairs.append((kind == "mic" ? (enhancedTrack ?? track) : track, a))
            audioParams.append((kind, AVMutableAudioMixInputParameters(track: a)))
            kinds.append(kind)
        }
        audioKinds = kinds

        // Camera (optional)
        var camTrack: AVAssetTrack?
        var camLength = 0.0
        var camOffset = 0.0
        var camTarget: AVMutableCompositionTrack?
        if let cam = project.camera {
            let camURL = folder.appendingPathComponent(cam.file)
            if FileManager.default.fileExists(atPath: camURL.path) {
                let camAsset = AVURLAsset(url: camURL)
                // KEEP a strong reference: an AVAssetTrack only weakly points at its asset. Before, the asset
                // was released right here, so adding the camera to the video failed silently (camera hidden
                // in playback and export, while the paused preview — which opens the file itself — worked).
                cameraAsset = camAsset
                camTrack = try await camAsset.loadTracks(withMediaType: .video).first
                camLength = try await camAsset.load(.duration).seconds
                // Camera sync: a late camera picture is shown earlier, so lips match the sound.
                camOffset = cam.startOffsetSeconds - state.settings.cameraDelay
                still.cameraOffset = camOffset
                if camTrack != nil {
                    camTarget = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
            }
        }

        // Lay the kept pieces one after another (this is what Split + Delete does).
        var cursor = CMTime.zero
        var newPieces: [(range: CMTimeRange, sourceStart: Double)] = []
        let ts: CMTimeScale = 600
        for seg in keptSegments {
            let segEnd = screenEnd > 0.1 ? min(seg.end, screenEnd) : seg.end
            let range = CMTimeRange(start: CMTime(seconds: seg.start, preferredTimescale: ts),
                                    end: CMTime(seconds: segEnd, preferredTimescale: ts))
            guard range.duration.seconds > 0.02 else { continue }
            try screen.insertTimeRange(range, of: screenTrack, at: cursor)
            let pieceEnd = cursor + range.duration
            for pair in audioPairs {
                try? pair.target.insertTimeRange(range, of: pair.source, at: cursor)
            }
            if let camTrack, let camTarget {
                let camStart = max(0, seg.start - camOffset)
                let camEnd = min(camLength, segEnd - camOffset)
                let insertAt = cursor + CMTime(seconds: (camStart + camOffset) - seg.start, preferredTimescale: ts)
                var camRange = CMTimeRange(start: CMTime(seconds: camStart, preferredTimescale: ts),
                                           end: CMTime(seconds: camEnd, preferredTimescale: ts))
                // Never let a camera piece run past the end of its screen piece. Rounding used to make it a
                // tiny bit longer; after many cuts (transcript editing) the camera ran past the end of the
                // video, AVFoundation rejected the whole edit — black preview and "Export failed: Operation Stopped".
                let room = pieceEnd - insertAt
                if CMTimeCompare(camRange.duration, room) > 0 { camRange.duration = room }
                if camEnd > camStart + 0.02 && camRange.duration.seconds > 0.02 && insertAt < pieceEnd {
                    do {
                        try camTarget.insertTimeRange(camRange, of: camTrack, at: insertAt)
                    } catch {
                        ErrorLog.shared.log("Editor: camera could not be added to the video: \(error.localizedDescription)",
                                            projectFolder: folder)
                    }
                }
            }
            newPieces.append((CMTimeRange(start: cursor, duration: range.duration), seg.start))
            cursor = cursor + range.duration
        }
        // Safety net: no track may be longer than the screen video (the video instructions must cover the
        // whole edit exactly, or both the preview and the export fail).
        for track in comp.tracks where CMTimeCompare(track.timeRange.end, cursor) > 0 {
            let extra = CMTimeRange(start: cursor, end: track.timeRange.end)
            track.removeTimeRange(extra)
        }
        pieces = newPieces
        cameraTrackID = camTarget?.trackID
        cameraSource = camTrack
        cameraSourceOffset = camOffset
        composition = comp

        let resumeAt = currentTime
        let item = AVPlayerItem(asset: comp)
        let previewComposition = makeVideoComposition(renderSize: previewRenderSize(), fps: 60)
        let mix = makeAudioMix()
        if let problem = ObjCExceptionCatcher.catching({
            item.videoComposition = previewComposition
            item.audioMix = mix
        }) {
            throw RecorderError.setup("The preview could not be prepared (\(problem)).")
        }
        lastPreviewSize = previewRenderSize()
        still.invalidate()
        player.replaceCurrentItem(with: item)
        seek(toSource: resumeAt)
    }

    // MARK: - Video composition / sizes

    func outputSize(shortSide: Double) -> CGSize {
        let ratio = settings.aspect.ratio(source: Double(sourceAspect))
        var w: Double, h: Double
        if ratio >= 1 { h = shortSide; w = shortSide * ratio } else { w = shortSide; h = shortSide / ratio }
        return CGSize(width: (w / 2).rounded() * 2, height: (h / 2).rounded() * 2)
    }

    private func previewRenderSize() -> CGSize { outputSize(shortSide: 720) }

    func makeVideoComposition(renderSize: CGSize, fps: Int) -> AVMutableVideoComposition {
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = ProCompositor.self
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        vc.renderSize = renderSize
        // One instruction per kept piece, each knowing where it starts in raw.mov.
        if pieces.isEmpty {
            let length = composition?.duration ?? CMTime(seconds: max(trimmedDuration, 0.1), preferredTimescale: 600)
            vc.instructions = [ProInstruction(timeRange: CMTimeRange(start: .zero, duration: length),
                                              screenTrackID: screenTrackID, cameraTrackID: cameraTrackID,
                                              trimStart: trimStart, editorID: id,
                                              cameraSource: cameraSource, cameraOffset: cameraSourceOffset)]
        } else {
            // The instructions must cover the composition from 0 to its very end with no gap; if any track is
            // still a hair longer than the screen pieces, the last instruction is stretched to cover it.
            let total = composition?.duration ?? .zero
            vc.instructions = pieces.enumerated().map { index, piece in
                var range = piece.range
                if index == pieces.count - 1, CMTimeCompare(total, range.end) > 0 {
                    range = CMTimeRange(start: range.start, end: total)
                }
                return ProInstruction(timeRange: range, screenTrackID: screenTrackID, cameraTrackID: cameraTrackID,
                                      trimStart: piece.sourceStart - piece.range.start.seconds, editorID: id,
                                      cameraSource: cameraSource, cameraOffset: cameraSourceOffset)
            }
        }
        return vc
    }

    func makeAudioMix() -> AVMutableAudioMix {
        let mix = AVMutableAudioMix()
        for entry in audioParams {
            let isSystem = entry.kind == "system"
            let muted = isSystem ? settings.systemMuted : settings.micMuted
            let volume = muted ? 0 : (isSystem ? settings.systemVolume : settings.micVolume)
            entry.params.setVolume(Float(volume), at: .zero)
        }
        mix.inputParameters = audioParams.map(\.params)
        return mix
    }

    var exportAsset: AVAsset? { composition }

    // MARK: - Render snapshot (what the compositor draws)

    private func pushSnapshot() {
        guard let events else { return }
        let s = settings

        let fillAspect: Double? = fillsFrame ? Double(outputSize(shortSide: 1080).width / outputSize(shortSide: 1080).height) : nil
        // Zooms are compared directly (printing the whole list into a string on every change was slow).
        let mKey = "\(s.cursorSmoothingOn)|\(s.cursorTension)|\(s.cursorFriction)|\(s.cursorTilt)|\(s.hideIdleCursor)|\(s.idleSeconds)|\(s.zoomSpeed)|\(duration)|\(fillAspect ?? 0)"
        if mKey != motionKey || state.zooms != motionZooms {
            motionZooms = state.zooms
            motion = MotionEngine.build(events: events, zooms: state.zooms, settings: s,
                                        duration: duration, videoSize: videoSize, fillAspect: fillAspect)
            motionKey = mKey
        }

        let bKey = "\(s.backgroundKind)|\(s.wallpaperID)|\(s.imagePath ?? "")|\(s.gradientIndex)|\(s.colorHex)"
        if bKey != backgroundKey {
            baseBackground = makeBaseBackground(s)
            backgroundKey = bKey
            backgroundCache = BackgroundCache()
        }

        let ppp = CGFloat(project?.source.pixelsPerPoint ?? 2)
        RenderState.shared.set(RenderSnapshot(settings: s, motion: motion, baseBackground: baseBackground,
                                              videoSize: videoSize, pixelsPerPoint: ppp, hasCamera: hasCamera,
                                              backgroundCache: backgroundCache),
                               for: id)
        previewAspect = outputSize(shortSide: 720).width / outputSize(shortSide: 720).height
        refreshPreview()
    }

    private func makeBaseBackground(_ s: RenderSettings) -> CIImage {
        let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        switch s.backgroundKind {
        case .wallpaper:
            return WallpaperLibrary.ciImage(for: Wallpaper(id: s.wallpaperID, name: ""))
                ?? WallpaperLibrary.gradientImage(WallpaperLibrary.gradients[0], size: canvas.size)
        case .image:
            if let path = s.imagePath, let img = WallpaperLibrary.ciImage(fileAt: path) { return img }
            return CIImage(color: CIColor.black).cropped(to: canvas)
        case .gradient:
            let presets = WallpaperLibrary.gradients
            return WallpaperLibrary.gradientImage(presets[min(max(s.gradientIndex, 0), presets.count - 1)], size: canvas.size)
        case .color:
            let color = CIColor(color: NSColor(hex: s.colorHex)) ?? CIColor.black
            return CIImage(color: color).cropped(to: canvas)
        }
    }

    /// Shows changes instantly. Paused: draw the frame directly (smooth while dragging sliders).
    /// Playing: the compositor already uses the newest settings. Only a new output shape reloads the player.
    private var previewFramesStale = false
    private var renewTask: Task<Void, Never>?

    private func refreshPreview() {
        guard let item = player.currentItem, composition != nil else { return }
        let size = previewRenderSize()
        if size != lastPreviewSize {
            refreshTask?.cancel()
            refreshTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard !Task.isCancelled else { return }
                let updated = makeVideoComposition(renderSize: size, fps: 60)
                if let problem = ObjCExceptionCatcher.catching({ item.videoComposition = updated }) {
                    report("Preview update failed: \(problem)")
                }
                lastPreviewSize = size
                still.invalidate()
            }
            return
        }
        if !isPlaying, let snapshot = RenderState.shared.snapshot(for: id) {
            still.request(snapshot: snapshot, sourceTime: currentTime, size: size)
        }
        // The player keeps frames it already prepared with the OLD look; mark them out of date so they are
        // re-rendered before playback (otherwise color grading etc. showed only when paused / in export).
        previewFramesStale = true
        if isPlaying {
            renewTask?.cancel()
            renewTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)      // wait until the slider settles
                guard !Task.isCancelled else { return }
                self.renewPlayerFrames()
            }
        }
    }

    /// Gives the player a fresh video composition so it re-renders every frame with the current settings.
    private func renewPlayerFrames() {
        guard previewFramesStale, let item = player.currentItem, composition != nil else { return }
        previewFramesStale = false
        let updated = makeVideoComposition(renderSize: previewRenderSize(), fps: 60)
        if let problem = ObjCExceptionCatcher.catching({ item.videoComposition = updated }) {
            report("Preview update failed: \(problem)")
        }
    }

    // MARK: - Changes, undo/redo, autosave

    private func stateDidChange(from old: EditState) {
        if !applyingProgrammatically { scheduleUndoCommit() }
        scheduleSave()
        if old.settings.trimStart != state.settings.trimStart || old.settings.trimEnd != state.settings.trimEnd
            || old.settings.splits != state.settings.splits || old.settings.removedClips != state.settings.removedClips {
            scheduleRebuild()
        }
        if old.settings.cameraDelay != state.settings.cameraDelay {
            if let device = project?.camera?.deviceName { CameraDelays.save(state.settings.cameraDelay, for: device) }
            scheduleRebuild()
        }
        if old.settings.audioEnhance != state.settings.audioEnhance
            || Int(old.settings.audioBoostDB.rounded()) != Int(state.settings.audioBoostDB.rounded()) {
            audioEnhanceChanged()
        }
        if old.settings.micVolume != state.settings.micVolume || old.settings.systemVolume != state.settings.systemVolume
            || old.settings.micMuted != state.settings.micMuted || old.settings.systemMuted != state.settings.systemMuted {
            let mix = makeAudioMix()
            _ = ObjCExceptionCatcher.catching { self.player.currentItem?.audioMix = mix }
        }
        pushSnapshot()
    }

    private func scheduleUndoCommit() {
        undoTask?.cancel()
        undoTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            commitUndo()
        }
    }

    private func commitUndo() {
        guard let committed, committed != state else { return }
        undoStack.append(committed)
        if undoStack.count > 150 { undoStack.removeFirst() }
        redoStack.removeAll()
        self.committed = state
        updateUndoFlags()
    }

    func undo() {
        undoTask?.cancel()
        commitUndo()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        applyingProgrammatically = true
        state = previous
        applyingProgrammatically = false
        committed = state
        updateUndoFlags()
    }

    func redo() {
        undoTask?.cancel()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        applyingProgrammatically = true
        state = next
        applyingProgrammatically = false
        committed = state
        updateUndoFlags()
    }

    private func updateUndoFlags() {
        canUndo = !undoStack.isEmpty || (committed != nil && committed != state)
        canRedo = !redoStack.isEmpty
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            saveNow()
        }
        canUndo = true
    }

    func saveNow() {
        guard var project else { return }
        project.settings = state.settings
        project.zooms = state.zooms
        do {
            try ProjectStore.write(project, to: folder.appendingPathComponent(ProjectStore.projectName))
            self.project = project
        } catch {
            report("Could not save project.json: \(error.localizedDescription)")
        }
    }

    func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            do {
                try await rebuildComposition()
                pushSnapshot()
            } catch {
                report("Could not apply the trim: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Playback

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            if clock.compTime >= trimmedDuration - 0.05 { seek(toSource: keptSegments.first?.start ?? trimStart) }
            renewPlayerFrames()          // play with the CURRENT look (color, layout…), not stale frames
            player.play()
        }
    }

    func skip(_ seconds: Double) { seek(toSource: currentTime + seconds) }

    func seek(toSource t: Double) {
        let c = min(max(compTime(forSource: t), 0), trimmedDuration)
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        still.invalidate()
        clock.compTime = c
        clock.time = sourceTime(forComp: c)
    }

    // MARK: - Split & cut

    /// Cut the recording at the playhead (⌘B).
    func splitAtPlayhead() {
        let t = currentTime
        guard t > trimStart + 0.1, t < trimEnd - 0.1 else {
            report("Move the playhead inside the clip to split it.")
            return
        }
        guard !state.settings.splits.contains(where: { abs($0 - t) < 0.1 }) else { return }
        var s = settings
        s.splits.append(t)
        s.splits.sort()
        settings = s
        selectedClipID = segments.first { $0.start <= t + 0.001 && t < $0.end }?.id
    }

    /// Delete a piece (it is skipped in the preview and export; you can restore it).
    func deleteClip(_ clip: ClipSegment) {
        guard keptSegments.count > 1 else {
            report("That's the only piece left — split the clip first, then delete the part you don't want.")
            return
        }
        var s = settings
        s.removedClips.append(ClipRange(start: clip.start, end: clip.end))
        settings = s
        selectedClipID = nil
    }

    func restoreClip(_ clip: ClipSegment) {
        let mid = (clip.start + clip.end) / 2
        var s = settings
        s.removedClips.removeAll { $0.contains(mid) }
        settings = s
    }

    /// Remove a split point (joins two pieces again).
    func removeSplit(at t: Double) {
        var s = settings
        s.splits.removeAll { abs($0 - t) < 0.01 }
        settings = s
    }

    func deleteSelected() {
        if let clip = selectedClip { deleteClip(clip) }
        else if let id = selectedZoomID { deleteZoom(id) }
    }

    // MARK: - Zoom editing

    func addZoom(at t: Double? = nil) {
        let start = min(max(t ?? currentTime, trimStart), max(trimStart, trimEnd - 0.5))
        let end = min(start + 2, trimEnd)
        let w = Double(videoSize.width), h = Double(videoSize.height)
        let cursor = motion.frameCount > 0 ? motion.cursor[motion.index(start)] : CGPoint(x: w / 2, y: h / 2)
        let block = ZoomBlock(start: start, end: end, scale: settings.defaultZoom,
                              centerX: Double(cursor.x) / w, centerY: Double(cursor.y) / h,
                              isAuto: false, followCursor: true)
        state.zooms.append(block)
        state.zooms.sort { $0.start < $1.start }
        selectedZoomID = block.id
    }

    func updateZoom(_ id: UUID, _ change: (inout ZoomBlock) -> Void) {
        guard let index = state.zooms.firstIndex(where: { $0.id == id }) else { return }
        var block = state.zooms[index]
        change(&block)
        block.start = min(max(0, block.start), duration - 0.2)
        block.end = min(max(block.start + 0.2, block.end), duration)
        block.isAuto = false
        state.zooms[index] = block
    }

    func deleteZoom(_ id: UUID) {
        state.zooms.removeAll { $0.id == id }
        if selectedZoomID == id { selectedZoomID = nil }
    }

    func applyZoomLevelToAll(_ level: Double) {
        for i in state.zooms.indices { state.zooms[i].scale = level }
    }

    /// "Stay zoomed" slider: changes how long zooms hold and re-detects the auto zooms right away.
    func setZoomHold(_ seconds: Double) {
        guard let events else { return }
        var s = settings
        s.zoomHold = seconds
        let manual = state.zooms.filter { !$0.isAuto }
        let auto = MotionEngine.autoZooms(events: events, settings: s, duration: duration)
            .filter { a in !manual.contains { m in a.start < m.end && m.start < a.end } }
        state = EditState(settings: s, zooms: (manual + auto).sorted { $0.start < $1.start })
    }

    func regenerateAutoZooms() {
        guard let events else { return }
        let manual = state.zooms.filter { !$0.isAuto }
        let auto = MotionEngine.autoZooms(events: events, settings: settings, duration: duration)
            .filter { a in !manual.contains { m in a.start < m.end && m.start < a.end } }
        state.zooms = (manual + auto).sorted { $0.start < $1.start }
    }

    // MARK: - Shared links

    var shares: [ShareRecord] { project?.shares ?? [] }

    func addShare(_ record: ShareRecord) {
        guard var project else { return }
        project.shares = (project.shares ?? []) + [record]
        self.project = project
        saveNow()
    }

    /// Turns a public link off (the video stays private in your Drive).
    func stopSharing(_ record: ShareRecord) async {
        guard let permissionID = record.permissionID, record.isPublic else { return }
        do {
            let account = GoogleDriveAccount.shared
            try await DriveUploader.stopSharing(fileID: record.fileID, permissionID: permissionID,
                                                token: { try await account.validAccessToken() })
            if let code = record.pageCode {
                do { try await GitHubPages.remove(code: code) } catch {
                    report("Sharing stopped, but the share page could not be removed from GitHub: \(error.localizedDescription)")
                }
            }
            guard var project else { return }
            project.shares = project.shares?.map { r in
                var copy = r
                if r.fileID == record.fileID { copy.isPublic = false }
                return copy
            }
            self.project = project
            saveNow()
        } catch {
            report("Could not stop sharing: \(error.localizedDescription)")
        }
    }

    // MARK: - Presets

    func apply(_ preset: LookPreset) {
        var s = settings
        preset.apply(&s)
        settings = s
    }

    func saveLookAsDefault() { LookPreset.saveDefault(settings) }

    // MARK: - Errors

    func report(_ message: String) {
        ErrorLog.shared.log(message, projectFolder: folder)
        errorMessage = message
    }
}

/// Reads the loudness of the first audio track to draw the sound wave on the timeline.
/// Reads audio in its own sample rate (Apple's reader rejects unusual conversions) and never crashes:
/// any problem simply gives a flat line.
enum Waveform {
    static func peaks(url: URL, buckets: Int) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let length = try? await asset.load(.duration), length.seconds > 0,
              let reader = try? AVAssetReader(asset: asset) else { return [] }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        var output: AVAssetReaderTrackOutput?
        let problem = ObjCExceptionCatcher.catching {
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            o.alwaysCopiesSampleData = false
            if reader.canAdd(o) { reader.add(o); output = o }
        }
        guard problem == nil, let output else {
            if let problem { ErrorLog.shared.note("Sound wave skipped: \(problem)") }
            return []
        }
        var started = false
        _ = ObjCExceptionCatcher.catching { started = reader.startReading() }
        guard started else { return [] }

        // One peak per bucket; each audio chunk goes to the bucket of its timestamp.
        var peaks = [Float](repeating: 0, count: buckets)
        let total = length.seconds
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return [] }     // timed out or the editor closed
            let t = buffer.presentationTimeStamp.seconds
            guard t.isFinite, let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var size = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &size,
                                              totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
                  let pointer, size >= 2 else { continue }
            let count = size / 2
            var peak: Int32 = 0
            pointer.withMemoryRebound(to: Int16.self, capacity: count) { samples in
                var i = 0
                while i < count {                       // every 4th sample is plenty for a drawing
                    peak = max(peak, abs(Int32(samples[i])))
                    i += 4
                }
            }
            let index = min(buckets - 1, max(0, Int(t / total * Double(buckets))))
            peaks[index] = max(peaks[index], Float(peak))
        }
        // Fill tiny gaps between chunks so the wave looks continuous
        for i in 1..<max(peaks.count, 1) where peaks[i] == 0 { peaks[i] = peaks[i - 1] * 0.6 }
        let maxPeak = max(peaks.max() ?? 1, 1)
        return peaks.map { $0 / maxPeak }
    }
}
