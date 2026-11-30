import Foundation
import CoreGraphics

// These are the shapes of the files saved in each project folder.
// project.json  -> ProjectFile
// events.json   -> EventsFile

struct CodableRect: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ r: CGRect) {
        x = Double(r.origin.x)
        y = Double(r.origin.y)
        width = Double(r.width)
        height = Double(r.height)
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

enum SourceKind: String, Codable, CaseIterable, Identifiable {
    case display
    case window
    var id: String { rawValue }
    var label: String { self == .display ? "Full Screen" : "Window" }
}

/// The frame shape of the camera bubble.
enum CameraShape: String, Codable, CaseIterable, Identifiable {
    case circle
    case squircle
    case square
    case roundedRectangle      // "Wide"
    case portrait              // "Tall"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .circle: return "Circle"
        case .squircle: return "Squircle"
        case .square: return "Square"
        case .roundedRectangle: return "Wide"
        case .portrait: return "Tall"
        }
    }

    /// width / height
    var aspect: Double {
        switch self {
        case .roundedRectangle: return 16.0 / 9.0
        case .portrait: return 3.0 / 4.0
        default: return 1
        }
    }

    /// Corner radius as a fraction of the shorter side.
    var cornerFraction: Double {
        switch self {
        case .circle: return 0.5
        case .squircle: return 0.25
        case .square: return 0.06
        case .roundedRectangle, .portrait: return 0.15
        }
    }

    /// The matching editor shape.
    var bubbleShape: BubbleShape {
        switch self {
        case .circle: return .circle
        case .squircle: return .squircle
        case .square: return .square
        case .roundedRectangle: return .wide
        case .portrait: return .tall
        }
    }
}

/// Camera bubble shapes in the editor (one click sets aspect + roundness; Roundness slider fine-tunes).
enum BubbleShape: String, CaseIterable, Identifiable {
    case circle, squircle, square, wide, tall
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var aspect: CameraAspect {
        switch self {
        case .circle, .squircle, .square: return .square
        case .wide: return .wide
        case .tall: return .tall
        }
    }
    /// 1 = fully round ends (circle for a square)
    var roundness: Double {
        switch self {
        case .circle: return 1
        case .squircle: return 0.5
        case .square: return 0.12
        case .wide, .tall: return 0.3
        }
    }
    /// Which shape the current settings match (nil = custom roundness).
    static func matching(aspect: CameraAspect, roundness: Double) -> BubbleShape? {
        allCases.first { $0.aspect == aspect && abs($0.roundness - roundness) < 0.02 }
    }
}

enum CameraSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    /// Height of the bubble on screen, in points.
    var points: Double {
        switch self {
        case .small: return 150
        case .medium: return 210
        case .large: return 290
        }
    }
}

struct SourceInfo: Codable {
    var kind: SourceKind
    var name: String
    /// The recorded area in global screen points (top-left origin, CoreGraphics style).
    var frameInScreenPoints: CodableRect
    /// How many video pixels make one screen point (2 on Retina screens).
    var pixelsPerPoint: Double
}

struct VideoInfo: Codable {
    var file: String
    var width: Int
    var height: Int
    var fps: Int
    var codec: String
    var hasMicAudio: Bool
    var hasSystemAudio: Bool
    /// Order of the audio tracks inside raw.mov, e.g. ["mic", "system"].
    var audioTracks: [String]
}

struct CameraInfo: Codable {
    var file: String
    var deviceName: String
    var width: Int
    var height: Int
    /// camera.mov starts this many seconds after raw.mov starts (can be negative).
    var startOffsetSeconds: Double
    var shape: CameraShape
    var size: CameraSize
    var mirrored: Bool
    /// White outline around the bubble (chosen before recording). nil in older recordings = no outline.
    var outline: Bool?
}

/// A pause, measured on the final timeline (seconds since raw.mov start).
struct PauseMark: Codable {
    var atSeconds: Double
    var pausedForSeconds: Double
}

// MARK: - Editor settings (saved in project.json → "settings")

enum BackgroundKind: String, Codable, CaseIterable, Identifiable {
    case wallpaper, image, gradient, color
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum CameraAspect: String, Codable, CaseIterable, Identifiable {
    case square, wide, tall
    var id: String { rawValue }
    var label: String { self == .square ? "Square" : (self == .wide ? "Wide" : "Tall") }
    var ratioText: String { self == .square ? "1:1" : (self == .wide ? "16:9" : "3:4") }
    /// width / height
    var value: Double { self == .square ? 1 : (self == .wide ? 16.0 / 9.0 : 3.0 / 4.0) }
}

/// How a vertical (9:16) video is laid out. The screen recording always stays horizontal (except "Follow").
enum VerticalLayout: String, Codable, CaseIterable, Identifiable {
    case split, center, free, follow
    var id: String { rawValue }
    var label: String {
        switch self {
        case .split: return "Split"
        case .center: return "Centered"
        case .free: return "Freeform"
        case .follow: return "Follow"
        }
    }
    var subtitle: String {
        switch self {
        case .split: return "Screen and you in two parts (swap which one is on top)"
        case .center: return "Screen in the middle, camera bubble on top"
        case .free: return "Place and size the screen and your camera anywhere"
        case .follow: return "Screen fills the frame and follows your cursor"
        }
    }
}

enum CameraZoomBehavior: String, Codable, CaseIterable, Identifiable {
    case nothing, reduce, hide
    var id: String { rawValue }
    var label: String { self == .nothing ? "Do Nothing" : (self == .reduce ? "Reduce Size" : "Hide") }
}

enum OutputAspect: String, Codable, CaseIterable, Identifiable {
    case auto, mac, wide, vertical, square, classic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Mac screen"
        case .mac: return "16:10"
        case .wide: return "16:9"
        case .vertical: return "9:16"
        case .square: return "1:1"
        case .classic: return "4:3"
        }
    }
    func ratio(source: Double) -> Double {
        switch self {
        case .auto: return source
        case .mac: return 16.0 / 10.0
        case .wide: return 16.0 / 9.0
        case .vertical: return 9.0 / 16.0
        case .square: return 1
        case .classic: return 4.0 / 3.0
        }
    }
}

/// Cursor motion styles — the same spring settings Canvid's names refer to (tension, friction).
enum CursorMotion: String, Codable, CaseIterable, Identifiable {
    case molasses, standard, gentle, stiff, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .molasses: return "Molasses"
        case .standard: return "Default"
        case .gentle: return "Gentle"
        case .stiff: return "Stiff"
        case .custom: return "Custom"
        }
    }
    var tension: Double {
        switch self {
        case .molasses: return 280
        case .standard: return 170
        case .gentle, .custom: return 120
        case .stiff: return 210
        }
    }
    var friction: Double {
        switch self {
        case .molasses: return 120
        case .standard: return 26
        case .gentle, .custom: return 14
        case .stiff: return 20
        }
    }
    static let presets: [CursorMotion] = [.molasses, .standard, .gentle, .stiff]
}

enum CursorStyle: String, Codable, CaseIterable, Identifiable {
    case mac, windows, touch
    var id: String { rawValue }
    var label: String { self == .mac ? "Mac" : (self == .windows ? "Windows" : "Touch") }
}

enum ClickEffect: String, Codable, CaseIterable, Identifiable {
    case none, ripple
    var id: String { rawValue }
    var label: String { self == .none ? "None" : "Ripple" }
}

/// A piece of the recording that was split off and deleted (seconds in raw.mov).
struct ClipRange: Codable, Equatable, Hashable {
    var start: Double
    var end: Double
    func contains(_ t: Double) -> Bool { t >= start && t <= end }
}

/// How the screen sits in the output frame.
enum FrameFit: String, Codable, CaseIterable, Identifiable {
    case auto, fit, fill
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .fit: return "Fit whole screen"
        case .fill: return "Fill & follow cursor"
        }
    }
    /// Fill crops the screen to the frame and follows the cursor. Auto = fill for vertical / square videos.
    func fills(outputRatio: Double) -> Bool {
        switch self {
        case .auto: return outputRatio <= 1.0001
        case .fit: return false
        case .fill: return true
        }
    }
}

enum ExportResolution: String, Codable, CaseIterable, Identifiable {
    case p1080, p2160
    var id: String { rawValue }
    var label: String { self == .p1080 ? "1080p" : "4K" }
    var shortSide: Double { self == .p1080 ? 1080 : 2160 }
}

/// Every look-and-feel choice made in the editor. Missing keys fall back to defaults,
/// so older project files still open.
struct RenderSettings: Codable, Equatable {
    var editorInitialized = false
    /// Bumped when auto-zoom / cursor rules improve, so older projects update themselves once.
    var rulesVersion = 3

    // Background
    var backgroundKind: BackgroundKind = .wallpaper
    var wallpaperID: String = "asset:Wallpaper"
    var imagePath: String? = nil
    var gradientIndex: Int = 0
    var colorHex: String = "#0B0716"
    var backgroundBlur: Double = 0            // 0…1

    // Shape
    var padding: Double = 0.07                // fraction of output width
    var cornerRadius: Double = 0.022          // fraction of output height
    var shadow: Double = 0.55                 // 0…1
    var screenOffsetX: Double = 0             // -1 (left) … 1 (right)
    var screenOffsetY: Double = 0             // -1 (up) … 1 (down)

    // Cursor
    var showCursor = true
    var cursorScale: Double = 1.5
    var cursorSmoothing: Double = 0.65        // 0 = raw, 1 = very smooth (Canvid-like glide ≈ 0.6–0.7)
    var hideIdleCursor = true
    var idleSeconds: Double = 3
    var clickRipple = true
    var cursorSmoothingOn = true
    var cursorMotion: CursorMotion = .gentle
    var cursorTension: Double = 120
    var cursorFriction: Double = 14
    var cursorTilt = true
    var cursorStyle: CursorStyle = .mac
    var clickEffect: ClickEffect = .none

    // Camera
    var showCamera = true
    var cameraAspect: CameraAspect = .square
    var cameraPosition: Int = 6               // 0…8, row by row from top-left (6 = bottom-left)
    var cameraMirror = true
    var cameraOutline = false                 // thin white line around the camera
    var cameraDelay: Double = 0               // camera sync: how late the camera picture arrives (seconds)
    var cameraShadow = false                  // soft shadow under the camera
    var cameraRoundness: Double = 1           // 1 = circle (for square)
    var cameraOffset: Double = 0.03           // fraction of output width
    var cameraSize: Double = 0.30             // fraction of output height
    var cameraDuringZoom: CameraZoomBehavior = .reduce

    // Zoom
    var autoZoom = true
    var defaultZoom: Double = 2.0
    var zoomSpeed: Double = 0.5               // 0 = slow & floaty, 1 = snappy
    /// How long the view stays zoomed after the last click. Clicks closer together than this share one zoom.
    var zoomHold: Double = 1.5

    // Audio
    var micVolume: Double = 1
    var audioEnhance = false                  // "Enhance voice": cleaner, louder, even microphone
    // Color grading (look + adjustments), separately for the screen and the camera
    var screenGrade = ColorGrade()
    // Vertical (9:16) layout
    var verticalLayout: VerticalLayout = .split
    var splitRatio: Double = 0.5              // part of the height used by the screen (split screen)
    var splitCameraFill = true                // camera fills the whole bottom area (split screen)
    var splitCameraSize: Double = 0.85        // camera size inside the bottom area when not filling
    var verticalScreenSize: Double = 1        // screen width in "Centered" (1 = full width)
    var splitCameraOnTop = false              // split screen: camera above the screen
    // Freeform (vertical): centres are 0…1 of the frame (x from left, y from top); sizes are × frame width
    var freeScreenX: Double = 0.5
    var freeScreenY: Double = 0.3
    var freeScreenScale: Double = 1.0         // 1 = full width; up to 2.5 = bigger than the frame (edges cropped)
    var freeCameraX: Double = 0.5
    var freeCameraY: Double = 0.75
    var freeCameraSize: Double = 0.8
    var freeCameraBehind = false              // camera behind the screen instead of in front
    var cameraGrade = ColorGrade()
    var audioBoostDB: Double = 0              // extra voice volume, 0…+12 dB (made into the processed mic file)
    var systemVolume: Double = 0.8
    var micMuted = false
    var systemMuted = false

    // Output
    /// .auto = exactly the shape of your screen (no side bars). MacBooks with a notch are ~1.54:1, not 16:10.
    var aspect: OutputAspect = .auto
    var frameFit: FrameFit = .auto
    var exportResolution: ExportResolution = .p1080
    var exportFPS: Int = 60
    var trimStart: Double = 0
    var trimEnd: Double? = nil
    /// Cut points made with Split (seconds in raw.mov)
    var splits: [Double] = []
    /// Pieces deleted after splitting
    var removedClips: [ClipRange] = []
}

extension KeyedDecodingContainer {
    /// Decodes a value, or returns `fallback` if it is missing or has the wrong type.
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

extension RenderSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RenderSettings()
        editorInitialized = c.value(.editorInitialized, d.editorInitialized)
        rulesVersion = c.value(.rulesVersion, 1)
        backgroundKind = c.value(.backgroundKind, d.backgroundKind)
        wallpaperID = c.value(.wallpaperID, d.wallpaperID)
        imagePath = c.value(.imagePath, d.imagePath)
        gradientIndex = c.value(.gradientIndex, d.gradientIndex)
        colorHex = c.value(.colorHex, d.colorHex)
        backgroundBlur = c.value(.backgroundBlur, d.backgroundBlur)
        padding = c.value(.padding, d.padding)
        cornerRadius = c.value(.cornerRadius, d.cornerRadius)
        shadow = c.value(.shadow, d.shadow)
        screenOffsetX = c.value(.screenOffsetX, d.screenOffsetX)
        screenOffsetY = c.value(.screenOffsetY, d.screenOffsetY)
        showCursor = c.value(.showCursor, d.showCursor)
        cursorScale = c.value(.cursorScale, d.cursorScale)
        cursorSmoothing = c.value(.cursorSmoothing, d.cursorSmoothing)
        hideIdleCursor = c.value(.hideIdleCursor, d.hideIdleCursor)
        idleSeconds = c.value(.idleSeconds, d.idleSeconds)
        clickRipple = c.value(.clickRipple, d.clickRipple)
        cursorSmoothingOn = c.value(.cursorSmoothingOn, d.cursorSmoothingOn)
        cursorMotion = c.value(.cursorMotion, d.cursorMotion)
        cursorTension = c.value(.cursorTension, d.cursorTension)
        cursorFriction = c.value(.cursorFriction, d.cursorFriction)
        cursorTilt = c.value(.cursorTilt, d.cursorTilt)
        cursorStyle = c.value(.cursorStyle, d.cursorStyle)
        clickEffect = c.value(.clickEffect, d.clickEffect)
        showCamera = c.value(.showCamera, d.showCamera)
        cameraAspect = c.value(.cameraAspect, d.cameraAspect)
        cameraPosition = c.value(.cameraPosition, d.cameraPosition)
        cameraMirror = c.value(.cameraMirror, d.cameraMirror)
        cameraOutline = c.value(.cameraOutline, d.cameraOutline)
        cameraDelay = c.value(.cameraDelay, d.cameraDelay)
        cameraShadow = c.value(.cameraShadow, d.cameraShadow)
        cameraRoundness = c.value(.cameraRoundness, d.cameraRoundness)
        cameraOffset = c.value(.cameraOffset, d.cameraOffset)
        cameraSize = c.value(.cameraSize, d.cameraSize)
        cameraDuringZoom = c.value(.cameraDuringZoom, d.cameraDuringZoom)
        autoZoom = c.value(.autoZoom, d.autoZoom)
        defaultZoom = c.value(.defaultZoom, d.defaultZoom)
        zoomSpeed = c.value(.zoomSpeed, d.zoomSpeed)
        zoomHold = c.value(.zoomHold, d.zoomHold)
        micVolume = c.value(.micVolume, d.micVolume)
        audioEnhance = c.value(.audioEnhance, d.audioEnhance)
        screenGrade = c.value(.screenGrade, d.screenGrade)
        verticalLayout = c.value(.verticalLayout, d.verticalLayout)
        splitRatio = c.value(.splitRatio, d.splitRatio)
        splitCameraFill = c.value(.splitCameraFill, d.splitCameraFill)
        splitCameraSize = c.value(.splitCameraSize, d.splitCameraSize)
        verticalScreenSize = c.value(.verticalScreenSize, d.verticalScreenSize)
        splitCameraOnTop = c.value(.splitCameraOnTop, d.splitCameraOnTop)
        freeScreenX = c.value(.freeScreenX, d.freeScreenX)
        freeScreenY = c.value(.freeScreenY, d.freeScreenY)
        freeScreenScale = c.value(.freeScreenScale, d.freeScreenScale)
        freeCameraX = c.value(.freeCameraX, d.freeCameraX)
        freeCameraY = c.value(.freeCameraY, d.freeCameraY)
        freeCameraSize = c.value(.freeCameraSize, d.freeCameraSize)
        freeCameraBehind = c.value(.freeCameraBehind, d.freeCameraBehind)
        cameraGrade = c.value(.cameraGrade, d.cameraGrade)
        audioBoostDB = c.value(.audioBoostDB, d.audioBoostDB)
        systemVolume = c.value(.systemVolume, d.systemVolume)
        micMuted = c.value(.micMuted, d.micMuted)
        systemMuted = c.value(.systemMuted, d.systemMuted)
        aspect = c.value(.aspect, d.aspect)
        frameFit = c.value(.frameFit, d.frameFit)
        exportResolution = c.value(.exportResolution, d.exportResolution)
        exportFPS = c.value(.exportFPS, d.exportFPS)
        trimStart = c.value(.trimStart, d.trimStart)
        trimEnd = c.value(.trimEnd, d.trimEnd)
        splits = c.value(.splits, d.splits)
        removedClips = c.value(.removedClips, d.removedClips)
    }
}

/// A zoom block on the timeline. Times are seconds in raw.mov.
struct ZoomBlock: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var start: Double
    var end: Double
    var scale: Double
    /// Used when `followCursor` is false (Manual mode): zoom target, 0…1 of the video.
    var centerX: Double
    var centerY: Double
    var isAuto: Bool
    /// Auto mode: the zoomed view gently follows the cursor.
    var followCursor: Bool = true

    var duration: Double { end - start }
}

extension ZoomBlock {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        start = c.value(.start, 0)
        end = c.value(.end, 1)
        scale = c.value(.scale, 2)
        centerX = c.value(.centerX, 0.5)
        centerY = c.value(.centerY, 0.5)
        isAuto = c.value(.isAuto, false)
        followCursor = c.value(.followCursor, true)
    }
}

/// A video shared to Google Drive from this project.
struct ShareRecord: Codable, Equatable, Identifiable {
    var fileID: String
    var permissionID: String?
    var link: String
    var date: Date
    var fileName: String
    var isPublic: Bool
    var pageCode: String?          // Capro share page on GitHub Pages (short link + preview card)
    var id: String { fileID }
}

struct ProjectFile: Codable {
    var formatVersion: Int = 2
    var name: String
    var createdAt: Date
    /// "recording", "complete", "stopped-early" or "failed"
    var status: String
    var durationSeconds: Double
    var source: SourceInfo
    var video: VideoInfo
    var camera: CameraInfo?
    var pauses: [PauseMark] = []
    var settings = RenderSettings()
    var zooms: [ZoomBlock] = []
    var notes: [String] = []
    /// Links made with Share (nil in older projects)
    var shares: [ShareRecord]? = nil
}

struct MouseSample: Codable {
    /// Seconds since the first video frame (pauses removed).
    var t: Double
    /// Position in video pixels, origin top-left of raw.mov.
    var x: Double
    var y: Double
}

enum MouseButton: String, Codable { case left, right, other }
enum ClickPhase: String, Codable { case down, up }

struct ClickEvent: Codable {
    var t: Double
    var x: Double
    var y: Double
    var button: MouseButton
    var phase: ClickPhase
}

/// Where the camera bubble was on screen (it can be dragged while recording).
struct BubbleSample: Codable {
    var t: Double
    /// Bubble rectangle in video pixels, origin top-left of raw.mov.
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct EventsFile: Codable {
    var formatVersion: Int = 2
    var clock: String = "t = seconds since the first video frame of raw.mov (same host clock as the video, pauses removed)."
    var coordinates: String = "x, y = video pixels, origin top-left of raw.mov. Can be outside the video when the cursor leaves the recorded area."
    var videoWidth: Int
    var videoHeight: Int
    var moves: [MouseSample]
    var clicks: [ClickEvent]
    var cameraBubble: [BubbleSample]
}


extension RenderSettings {
    /// Is this output portrait (taller than wide)? Then the vertical layout is used.
    static func isPortrait(_ outputRatio: Double) -> Bool { outputRatio < 0.9 }

    /// The vertical layout in use for this output, or nil for landscape / square videos.
    func verticalLayout(outputRatio: Double) -> VerticalLayout? {
        Self.isPortrait(outputRatio) ? verticalLayout : nil
    }

    /// Does the screen fill (crop to) the frame? In vertical videos only "Follow cursor" does.
    func screenFills(outputRatio: Double) -> Bool {
        if let v = verticalLayout(outputRatio: outputRatio) { return v == .follow }
        return frameFit.fills(outputRatio: outputRatio)
    }
}


/// Camera sync remembered per camera (USB cameras like DJI deliver pictures a little late).
enum CameraDelays {
    private static let key = "camera.delays"
    static func saved(for device: String) -> Double? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double])?[device]
    }
    static func save(_ delay: Double, for device: String) {
        guard !device.isEmpty else { return }
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
        all[device] = delay
        UserDefaults.standard.set(all, forKey: key)
    }
}
