@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo

/// Everything the renderer needs for one version of the edit. Immutable; replaced on every change.
final class RenderSnapshot {
    let settings: RenderSettings
    let motion: MotionTrack
    let baseBackground: CIImage          // unscaled wallpaper / image / gradient / colour
    let videoSize: CGSize                // raw.mov pixel size
    let pixelsPerPoint: CGFloat          // raw.mov pixels per screen point (2 on Retina)
    let hasCamera: Bool
    let backgroundCache: BackgroundCache

    init(settings: RenderSettings, motion: MotionTrack, baseBackground: CIImage,
         videoSize: CGSize, pixelsPerPoint: CGFloat, hasCamera: Bool, backgroundCache: BackgroundCache) {
        self.settings = settings
        self.motion = motion
        self.baseBackground = baseBackground
        self.videoSize = videoSize
        self.pixelsPerPoint = pixelsPerPoint
        self.hasCamera = hasCamera
        self.backgroundCache = backgroundCache
    }

    /// Background scaled to fill `size` and blurred — made once, then reused for every frame.
    func background(for size: CGSize) -> CIImage {
        backgroundCache.image(base: baseBackground, blur: settings.backgroundBlur, size: size)
    }
}

/// Keeps finished (already scaled + blurred) backgrounds as plain pictures, so playing and dragging
/// sliders never re-blurs the wallpaper. Shared between snapshots while the background stays the same.
final class BackgroundCache: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [String: CIImage] = [:]
    private static let context = CIContext(options: [.cacheIntermediates: false])

    func image(base: CIImage, blur: Double, size: CGSize) -> CIImage {
        let key = "\(Int(size.width))x\(Int(size.height))-\(Int((blur * 200).rounded()))"
        lock.lock()
        if let cached = images[key] { lock.unlock(); return cached }
        lock.unlock()

        let rect = CGRect(origin: .zero, size: size)
        var image = base
        let extent = image.extent
        if extent.isInfinite || extent.isEmpty {
            image = image.cropped(to: rect)
        } else {
            let scale = max(size.width / extent.width, size.height / extent.height)
            image = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let w = extent.width * scale, h = extent.height * scale
            image = image.transformed(by: CGAffineTransform(translationX: (size.width - w) / 2, y: (size.height - h) / 2))
        }
        if blur > 0.001 {
            image = image.clampedToExtent().applyingGaussianBlur(sigma: blur * 60 * Double(size.width / 1920))
        }
        image = image.cropped(to: rect)
        // Bake it into a plain picture once (the blur is the expensive part).
        if let cg = Self.context.createCGImage(image, from: rect) {
            image = CIImage(cgImage: cg)
        }

        lock.lock()
        if images.count > 6 { images.removeAll() }       // dragging the blur slider makes many sizes; keep it small
        images[key] = image
        lock.unlock()
        return image
    }

    private var shadows: [String: CIImage] = [:]

    /// The screen's soft shadow, drawn once per layout and kept as a plain picture.
    func shadow(rect R: CGRect, radius: CGFloat, strength: Double, shortSide: CGFloat, outRect: CGRect) -> CIImage {
        func r(_ v: CGFloat) -> Int { Int((v * 2).rounded()) }
        let key = "\(r(R.minX)),\(r(R.minY)),\(r(R.width)),\(r(R.height))-\(r(radius))-\(Int(strength * 1000))-\(r(outRect.width))x\(r(outRect.height))"
        lock.lock()
        if let cached = shadows[key] { lock.unlock(); return cached }
        lock.unlock()
        var image = FrameRenderer.roundedRect(R, radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(0.75 * strength)))
            .transformed(by: CGAffineTransform(translationX: 0, y: -shortSide * 0.012))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(shortSide) * 0.03 * (0.4 + strength))
            .cropped(to: outRect)
        if let cg = Self.context.createCGImage(image, from: outRect, format: .RGBA8,
                                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
            image = CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: outRect.minX, y: outRect.minY))
        }
        lock.lock()
        if shadows.count > 6 { shadows.removeAll() }
        shadows[key] = image
        lock.unlock()
        return image
    }
}

/// Holds the current snapshot of every open editor, so the video compositor (which AVFoundation
/// creates by itself) can find the right one.
final class RenderState {
    static let shared = RenderState()
    private let lock = NSLock()
    private var snapshots: [UUID: RenderSnapshot] = [:]

    func snapshot(for id: UUID) -> RenderSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return snapshots[id]
    }

    func set(_ snapshot: RenderSnapshot?, for id: UUID) {
        lock.lock(); snapshots[id] = snapshot; lock.unlock()
    }
}

/// Draws one finished frame with Core Image.
enum FrameRenderer {
    static func render(screen: CVPixelBuffer, camera: CVPixelBuffer?, sourceTime t: Double,
                       outputSize O: CGSize, snapshot snap: RenderSnapshot) -> CIImage {
        render(screenImage: CIImage(cvPixelBuffer: screen), cameraImage: camera.map { CIImage(cvPixelBuffer: $0) },
               sourceTime: t, outputSize: O, snapshot: snap)
    }

    /// Same as above, from still images (used for instant previews while you drag sliders).
    static func render(screenImage: CIImage, cameraImage camera: CIImage?, sourceTime t: Double,
                       outputSize O: CGSize, snapshot snap: RenderSnapshot) -> CIImage {
        let s = snap.settings
        let outRect = CGRect(origin: .zero, size: O)
        let i = snap.motion.index(t)
        let hasMotion = snap.motion.frameCount > 0

        // 1. Background
        var frame = snap.background(for: O)

        // 2. Where the screen goes: padding, aspect-fit, rounded corners
        let W = screenImage.extent.width, H = screenImage.extent.height
        let shortSide = min(O.width, O.height)
        let pad = CGFloat(s.padding) * shortSide * (16.0 / 9.0)
        let avail = outRect.insetBy(dx: pad, dy: pad)
        // Fit = whole screen visible. Fill = screen cropped to the frame (vertical / square videos).
        let outputRatio = Double(O.width / O.height)
        let fills = s.screenFills(outputRatio: outputRatio)
        let vertical = s.verticalLayout(outputRatio: outputRatio)
        // Split screen: the screen sits in the top part, the camera in the bottom part.
        // The screen's part is never taller than the screen itself at full width — no empty bands; the camera
        // gets all the remaining height.
        let fullWidthHeight = (O.width - 2 * pad) * H / max(W, 1) + 2 * pad
        let topHeight = min(O.height * CGFloat(min(max(s.splitRatio, 0.25), 0.75)), fullWidthHeight)
        // Bands in Core Image coordinates (y up). Normally the screen is on top; "Camera on top" swaps them.
        let screenBand = s.splitCameraOnTop
            ? CGRect(x: 0, y: 0, width: O.width, height: topHeight)
            : CGRect(x: 0, y: O.height - topHeight, width: O.width, height: topHeight)
        let cameraBand = s.splitCameraOnTop
            ? CGRect(x: 0, y: topHeight, width: O.width, height: O.height - topHeight)
            : CGRect(x: 0, y: 0, width: O.width, height: O.height - topHeight)
        var R: CGRect
        if fills {
            R = avail
        } else if vertical == .split {
            let band = screenBand.insetBy(dx: pad, dy: pad)
            let fit = min(band.width / W, band.height / H)
            R = CGRect(x: band.midX - W * fit / 2, y: band.midY - H * fit / 2, width: W * fit, height: H * fit)
        } else if vertical == .free {
            // Freeform: any size (even bigger than the frame) and any position.
            let w = O.width * CGFloat(min(max(s.freeScreenScale, 0.3), 2.5))
            let h = w * H / max(W, 1)
            let cx = O.width * CGFloat(s.freeScreenX)
            let cy = O.height * (1 - CGFloat(s.freeScreenY))
            R = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
        } else {
            // Centered (vertical) uses a width slider; landscape fits the whole screen.
            let widthShare = vertical == .center ? CGFloat(min(max(s.verticalScreenSize, 0.4), 1)) : 1
            let fit = min(avail.width * widthShare / W, avail.height / H)
            R = CGRect(x: (O.width - W * fit) / 2, y: (O.height - H * fit) / 2, width: W * fit, height: H * fit)
        }
        // Position sliders: slide the screen into the free space (up to the frame edge).
        if vertical != .split && vertical != .free {
            let freeX = (O.width - R.width) / 2, freeY = (O.height - R.height) / 2
            R.origin.x += CGFloat(s.screenOffsetX) * freeX
            R.origin.y -= CGFloat(s.screenOffsetY) * freeY      // Core Image's y goes up
        }
        let radius = CGFloat(s.cornerRadius) * shortSide

        // 3. Screen content (+ click ripples + cursor), in raw.mov pixel space.
        // Color grade first, so the drawn cursor keeps its true colors.
        var content = ColorCube.apply(s.screenGrade, to: screenImage)
        let ppp = snap.pixelsPerPoint
        // Click effect: a thin, clean ring (no glow). Off by default.
        if hasMotion && s.clickEffect == .ripple {
            for click in snap.motion.clicks {
                let age = t - click.t
                guard age >= 0 && age < 0.45 else { continue }
                let p = CGPoint(x: click.p.x, y: H - click.p.y)
                let progress = CGFloat(age / 0.45)
                let r = (8 + 22 * progress) * ppp
                let line = 1.6 * ppp
                let alpha = 0.7 * (1 - progress)
                let white = CIColor(red: 1, green: 1, blue: 1, alpha: alpha)
                let clear = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
                let outer = CIFilter.radialGradient()
                outer.center = p; outer.radius0 = Float(r - 0.5); outer.radius1 = Float(r + 0.5)
                outer.color0 = white; outer.color1 = clear
                let inner = CIFilter.radialGradient()
                inner.center = p; inner.radius0 = Float(r - line - 0.5); inner.radius1 = Float(r - line + 0.5)
                inner.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1); inner.color1 = clear
                if let o = outer.outputImage, let n = inner.outputImage {
                    let ring = o.applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: n])
                        .cropped(to: CGRect(x: p.x - r - 2, y: p.y - r - 2, width: 2 * r + 4, height: 2 * r + 4))
                    content = ring.composited(over: content)
                }
            }
        }
        // Drawn cursor: style, size, tilt with movement, idle fade
        if hasMotion && s.showCursor && snap.motion.cursorAlpha[i] > 0.01 {
            let c = snap.motion.cursor[i]
            let art = CursorArt.art(for: s.cursorStyle)
            let scale = CGFloat(s.cursorScale) * ppp * 0.42      // 64px art ≈ 27pt at scale 1
            let tilt = i < snap.motion.cursorTilt.count ? snap.motion.cursorTilt[i] : 0
            var cursor = art.image
                .transformed(by: CGAffineTransform(translationX: -art.hotspot.x, y: -art.hotspot.y))
                .transformed(by: CGAffineTransform(rotationAngle: -tilt))       // lean right when moving right
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: c.x, y: H - c.y))
            let a = snap.motion.cursorAlpha[i]
            if a < 0.999 {
                cursor = cursor.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: a)])
            }
            content = cursor.composited(over: content)
        }
        content = content.cropped(to: CGRect(x: 0, y: 0, width: W, height: H))

        // 4. Zoom: show the visible part of the screen inside R
        let zoom = hasMotion ? snap.motion.zoomScale[i] : 1
        var center = hasMotion ? snap.motion.zoomCenter[i] : CGPoint(x: W / 2, y: H / 2)
        var baseW = W, baseH = H
        if fills {
            // The largest piece of the screen with the frame's shape.
            let frameAspect = R.width / max(R.height, 1)
            if frameAspect < W / H { baseW = H * frameAspect } else { baseH = W / frameAspect }
        }
        let visW = baseW / zoom, visH = baseH / zoom
        center.x = min(max(center.x, visW / 2), W - visW / 2)
        center.y = min(max(center.y, visH / 2), H - visH / 2)
        let visX = center.x - visW / 2
        let visY = (H - center.y) - visH / 2
        let k = R.width / visW
        content = content
            .transformed(by: CGAffineTransform(translationX: -visX, y: -visY))
            .transformed(by: CGAffineTransform(scaleX: k, y: k))
            .transformed(by: CGAffineTransform(translationX: R.minX, y: R.minY))
            .cropped(to: R)

        // 6. Camera (built here, drawn in front of the screen — or behind it in Freeform if chosen)
        var cameraLayer: CIImage?
        if s.showCamera, snap.hasCamera, let camera, vertical == .split {
            // Split screen: the camera is its own part of the frame (it does not shrink during zooms).
            let band = cameraBand.insetBy(dx: pad, dy: pad)
            var target = band
            if !s.splitCameraFill {
                let aspect = CGFloat(s.cameraAspect.value)
                var h = band.height * CGFloat(min(max(s.splitCameraSize, 0.2), 1))
                var w = h * aspect
                if w > band.width { w = band.width; h = w / aspect }
                target = CGRect(x: band.midX - w / 2, y: band.midY - h / 2, width: w, height: h)
            }
            if target.width > 4 && target.height > 4 {
                cameraLayer = cameraImage(camera, settings: s, outputSize: O, sizeFactor: 1, alpha: 1, target: target)
            }
        } else if s.showCamera, snap.hasCamera, let camera, vertical == .free {
            let aspect = CGFloat(s.cameraAspect.value)
            var w = O.width * CGFloat(min(max(s.freeCameraSize, 0.15), 1.2))
            var h = w / aspect
            if h > O.height * 0.95 { h = O.height * 0.95; w = h * aspect }
            let cx = O.width * CGFloat(s.freeCameraX)
            let cy = O.height * (1 - CGFloat(s.freeCameraY))
            cameraLayer = cameraImage(camera, settings: s, outputSize: O, sizeFactor: 1, alpha: 1,
                                      target: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h))
        } else if s.showCamera, snap.hasCamera, let camera {
            let amount = hasMotion ? snap.motion.zoomAmount[i] : 0
            var sizeFactor: CGFloat = 1
            var alpha: CGFloat = 1
            switch s.cameraDuringZoom {
            case .nothing: break
            case .reduce: sizeFactor = 1 - 0.4 * amount
            case .hide: alpha = 1 - amount
            }
            if alpha > 0.01 {
                cameraLayer = cameraImage(camera, settings: s, outputSize: O, sizeFactor: sizeFactor, alpha: alpha)
            }
        }
        let cameraBehind = vertical == .free && s.freeCameraBehind
        if cameraBehind, let cameraLayer { frame = cameraLayer.composited(over: frame) }

        // 5. Shadow + rounded screen
        if s.shadow > 0.01 {
            // The blurred shadow only changes when the layout changes (not during zooms), so it is drawn once
            // and reused — blurring it again for every frame was one of the heaviest steps in playback.
            let shadowShape = snap.backgroundCache.shadow(rect: R, radius: radius, strength: s.shadow,
                                                          shortSide: shortSide, outRect: outRect)
            frame = shadowShape.composited(over: frame)
        }
        let mask = roundedRect(R, radius: radius, color: .white)
        let rounded = content.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask,
        ])
        frame = rounded.composited(over: frame)
        if !cameraBehind, let cameraLayer { frame = cameraLayer.composited(over: frame) }

        return frame.cropped(to: outRect)
    }

    /// `target`: draw the camera exactly in this rectangle (split screen). Otherwise it is placed with the
    /// size / position grid / offset settings.
    private static func cameraImage(_ source: CIImage, settings s: RenderSettings, outputSize O: CGSize,
                                    sizeFactor: CGFloat, alpha: CGFloat, target: CGRect? = nil) -> CIImage {
        var cam = ColorCube.apply(s.cameraGrade, to: source)
        cam = cam.transformed(by: CGAffineTransform(translationX: -cam.extent.minX, y: -cam.extent.minY))
        let cw = cam.extent.width, ch = cam.extent.height
        if s.cameraMirror {
            cam = cam.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -cw, y: 0))
        }
        // Crop to the bubble's aspect (centre crop)
        let aspect = target.map { $0.width / max($0.height, 1) } ?? CGFloat(s.cameraAspect.value)
        var cropW = cw, cropH = cw / aspect
        if cropH > ch { cropH = ch; cropW = ch * aspect }
        let crop = CGRect(x: (cw - cropW) / 2, y: (ch - cropH) / 2, width: cropW, height: cropH)
        cam = cam.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))

        // Size + position (3×3 grid, offset from the frame edge) — relative to the shorter side,
        // so the bubble looks the same in 16:9, 9:16 and 1:1.
        let shortSide = min(O.width, O.height)
        var h = CGFloat(s.cameraSize) * shortSide * sizeFactor
        var w = h * aspect
        if w > O.width * 0.9 { w = O.width * 0.9; h = w / aspect }
        let off = CGFloat(s.cameraOffset) * shortSide * (16.0 / 9.0)
        let col = s.cameraPosition % 3, row = s.cameraPosition / 3
        var x: CGFloat = col == 0 ? off : (col == 1 ? (O.width - w) / 2 : O.width - w - off)
        let yTop: CGFloat = row == 0 ? off : (row == 1 ? (O.height - h) / 2 : O.height - h - off)
        var y = O.height - yTop - h
        if let target { x = target.minX; y = target.minY; w = target.width; h = target.height }
        let k = w / cropW
        cam = cam.transformed(by: CGAffineTransform(scaleX: k, y: k))
            .transformed(by: CGAffineTransform(translationX: x, y: y))
        let rect = CGRect(x: x, y: y, width: w, height: h)
        let radius = CGFloat(s.cameraRoundness) * min(w, h) / 2

        let mask = roundedRect(rect, radius: radius, color: CIColor(red: 1, green: 1, blue: 1, alpha: alpha))
        var bubble = cam.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask,
        ])
        if s.cameraShadow {       // off by default (you asked for no shadow)
            let shadow = roundedRect(rect, radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45 * alpha))
                .transformed(by: CGAffineTransform(translationX: 0, y: -h * 0.03))
                .clampedToExtent()
                .applyingGaussianBlur(sigma: Double(h) * 0.06)
                .cropped(to: rect.insetBy(dx: -h * 0.3, dy: -h * 0.3))
            bubble = bubble.composited(over: shadow)
        }
        if s.cameraOutline {
            // Thin white ring: white rounded rect minus a slightly smaller one
            let line = max(2, h * 0.014)
            let outer = roundedRect(rect, radius: radius, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.9 * alpha))
            let inner = roundedRect(rect.insetBy(dx: line, dy: line), radius: max(0, radius - line),
                                    color: CIColor(red: 1, green: 1, blue: 1, alpha: 1))
            let ring = outer.applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: inner])
            bubble = ring.composited(over: bubble)
        }
        return bubble
    }

    /// A filled rounded rectangle image.
    static func roundedRect(_ rect: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
        let half = min(rect.width, rect.height) / 2
        // A perfect circle (radius = half the size) makes CIRoundedRectangleGenerator draw NOTHING,
        // which hid the camera bubble at 100% roundness. Draw circles with a radial gradient instead,
        // and keep other radii a hair below half.
        if radius >= half - 0.5 && abs(rect.width - rect.height) < 1 {
            let g = CIFilter.radialGradient()
            g.center = CGPoint(x: rect.midX, y: rect.midY)
            g.radius0 = Float(max(0, half - 1))
            g.radius1 = Float(half)          // 1-pixel soft edge = smooth, no jaggies
            g.color0 = color
            g.color1 = CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0)
            return (g.outputImage ?? CIImage.empty()).cropped(to: rect)
        }
        let f = CIFilter.roundedRectangleGenerator()
        f.extent = rect
        f.radius = Float(max(0, min(radius, half - 0.5)))
        f.color = color
        return f.outputImage ?? CIImage.empty()
    }
}

// MARK: - AVFoundation video compositor

/// Tells the compositor which tracks hold the screen and the camera.
final class ProInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?
    let trimStart: Double
    let editorID: UUID
    /// camera.mov's video track + how many seconds after raw.mov it starts (read directly, see CameraFrameReader).
    let cameraSource: AVAssetTrack?
    let cameraOffset: Double

    init(timeRange: CMTimeRange, screenTrackID: CMPersistentTrackID, cameraTrackID: CMPersistentTrackID?,
         trimStart: Double, editorID: UUID, cameraSource: AVAssetTrack? = nil, cameraOffset: Double = 0) {
        self.timeRange = timeRange
        self.cameraSource = cameraSource
        self.cameraOffset = cameraOffset
        self.editorID = editorID
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        self.trimStart = trimStart
        var ids: [NSValue] = [NSNumber(value: screenTrackID)]
        if let cameraTrackID { ids.append(NSNumber(value: cameraTrackID)) }
        self.requiredSourceTrackIDs = ids
    }
}

/// Renders every frame for the preview player AND for export, using FrameRenderer.
final class ProCompositor: NSObject, AVVideoCompositing {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "Capro.compositor", qos: .userInitiated)
    private var renderContext: AVVideoCompositionRenderContext?
    private var cameraReader: CameraFrameReader?     // only used on `queue`
    private var lastScreen: CIImage?                 // only used on `queue`

    /// Take the decoder's own YUV frames (Core Image reads them directly on the GPU). Asking for BGRA made
    /// the decoder convert every full-size Retina frame first — a big part of the editor's playback lag.
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA,
        ] as [UInt32]]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        queue.sync { renderContext = newRenderContext }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            guard let instruction = request.videoCompositionInstruction as? ProInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "Capro", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: "A video frame could not be prepared."]))
                return
            }
            // A missing screen frame (right at a cut, or past the last frame of raw.mov) used to fail the request,
            // which stops the whole export ("Operation Stopped"). Show the previous frame instead.
            let screenImage: CIImage
            if let screen = request.sourceFrame(byTrackID: instruction.screenTrackID) {
                screenImage = CIImage(cvPixelBuffer: screen)
                self.lastScreen = screenImage
            } else if let lastScreen = self.lastScreen {
                screenImage = lastScreen
            } else {
                let size = RenderState.shared.snapshot(for: instruction.editorID)?.videoSize ?? request.renderContext.size
                screenImage = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
            }
            let size = request.renderContext.size
            let t = request.compositionTime.seconds + instruction.trimStart
            // Camera: read camera.mov directly (reliable during playback and export),
            // falling back to the composition's camera track.
            var camera: CVPixelBuffer?
            if let track = instruction.cameraSource {
                if self.cameraReader == nil { self.cameraReader = CameraFrameReader(track: track) }
                camera = self.cameraReader?.frame(at: t - instruction.cameraOffset)
            }
            if camera == nil { camera = instruction.cameraTrackID.flatMap { request.sourceFrame(byTrackID: $0) } }

            let image: CIImage
            if let snapshot = RenderState.shared.snapshot(for: instruction.editorID) {
                image = FrameRenderer.render(screenImage: screenImage, cameraImage: camera.map { CIImage(cvPixelBuffer: $0) },
                                             sourceTime: t, outputSize: size, snapshot: snapshot)
            } else {
                image = screenImage
            }
            Self.ciContext.render(image, to: output, bounds: CGRect(origin: .zero, size: size),
                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            request.finish(withComposedVideoFrame: output)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}
