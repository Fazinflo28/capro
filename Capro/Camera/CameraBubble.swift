import AppKit
@preconcurrency import AVFoundation
import QuartzCore

/// The floating camera bubble (like Loom). Always on top, can be dragged anywhere.
/// It is NOT burned into raw.mov — the camera is saved to camera.mov and placed in the
/// final video by the renderer (Phase 2), using the bubble positions logged in events.json.
@MainActor
final class CameraBubbleController {
    static let shared = CameraBubbleController()

    private var panel: NSPanel?
    private var bubbleView: CameraBubbleView?
    private var moveObserver: NSObjectProtocol?

    /// Called whenever the bubble moves or changes size (frame in global CG points, top-left origin).
    var onFrameChange: ((CGRect) -> Void)?

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(session: AVCaptureSession, shape: CameraShape, size: CameraSize, mirrored: Bool, outline: Bool) {
        if panel == nil { makePanel() }
        update(shape: shape, size: size, mirrored: mirrored, outline: outline)
        CameraManager.shared.feedsBubble = true
        panel?.orderFrontRegardless()
        reportFrame()
    }

    /// Moves the bubble so its top-left corner is at this global CG point (used when dragging in the preview).
    func move(toCGOrigin origin: CGPoint) {
        guard let panel else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        panel.setFrameOrigin(NSPoint(x: origin.x, y: primaryHeight - origin.y - panel.frame.height))
        reportFrame()
    }

    func hide() {
        CameraManager.shared.feedsBubble = false
        panel?.orderOut(nil)
        CameraManager.shared.bubbleLayer.flushAndRemoveImage()
    }

    func update(shape: CameraShape, size: CameraSize, mirrored: Bool, outline: Bool) {
        guard let panel, let bubbleView else { return }
        let height = size.points
        let width = height * shape.aspect
        let old = panel.frame
        let center = CGPoint(x: old.midX, y: old.midY)
        let frame = NSRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        bubbleView.shape = shape
        bubbleView.mirrored = mirrored
        bubbleView.outline = outline
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.panel?.invalidateShadow()
                self?.reportFrame()
            }
        })
    }

    /// Bubble frame in global CG points (top-left origin), or nil when hidden.
    var frameInScreenPoints: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return Self.toCG(panel.frame)
    }

    private func makePanel() {
        let start = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let rect = NSRect(x: start.minX + 40, y: start.minY + 40, width: 210, height: 210)
        let panel = NSPanel(contentRect: rect,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Slightly below 100% opacity: macOS then always draws what is underneath the bubble, so the
        // screen recording (which leaves the bubble out) does not get stale "glitch" pixels there.
        panel.alphaValue = 0.995
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]   // not .stationary: caused black holes in the recording during desktop swipes
        let view = CameraBubbleView(displayLayer: CameraManager.shared.bubbleLayer)
        panel.contentView = view
        self.panel = panel
        self.bubbleView = view

        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification,
                                                              object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reportFrame() }
        }
    }

    private func reportFrame() {
        if let frame = frameInScreenPoints { onFrameChange?(frame) }
    }

    /// AppKit (bottom-left origin) -> CoreGraphics global (top-left origin)
    static func toCG(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Shows the live camera cut to the chosen shape (circle, squircle, square, wide, tall) — exactly like the
/// final video, so you can see how much room you have. Uses a real shape mask, so it always matches.
final class CameraBubbleView: NSView {
    private let previewLayer: AVSampleBufferDisplayLayer
    private let root = CALayer()
    private let content = CALayer()          // holds the camera picture, cut by `shapeMask`
    private let shapeMask = CAShapeLayer()
    private let ring = CAShapeLayer()        // optional white outline

    var shape: CameraShape = .circle { didSet { applyShape() } }
    var mirrored: Bool = true { didSet { applyMirroring() } }
    var outline: Bool = false { didSet { applyShape() } }

    /// Shows frames the camera manager already receives. It never connects to the camera itself,
    /// so moving / resizing / mirroring the bubble cannot disturb the running camera.
    init(displayLayer: AVSampleBufferDisplayLayer) {
        previewLayer = displayLayer
        super.init(frame: NSRect(x: 0, y: 0, width: 210, height: 210))
        // Layer-hosting view: we own the layers, so AppKit never resets the mask.
        root.backgroundColor = NSColor.clear.cgColor
        content.backgroundColor = NSColor.black.cgColor
        content.mask = shapeMask
        previewLayer.videoGravity = .resizeAspectFill
        content.addSublayer(previewLayer)
        root.addSublayer(content)
        ring.fillColor = NSColor.clear.cgColor
        ring.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        ring.lineWidth = 3
        root.addSublayer(ring)
        layer = root
        wantsLayer = true
        applyShape()
        applyMirroring()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyShape()
    }

    override func layout() {
        super.layout()
        applyShape()
    }

    private func applyShape() {
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = b
        content.frame = b
        previewLayer.bounds = CGRect(origin: .zero, size: b.size)   // bounds + position: safe with the mirror transform
        previewLayer.position = CGPoint(x: b.midX, y: b.midY)
        let radius = min(b.width, b.height) * CGFloat(shape.cornerFraction)
        let path = CGPath(roundedRect: b, cornerWidth: radius, cornerHeight: radius, transform: nil)
        shapeMask.frame = b
        shapeMask.path = path
        ring.frame = b
        ring.path = CGPath(roundedRect: b.insetBy(dx: 1.5, dy: 1.5), cornerWidth: max(0, radius - 1.5),
                           cornerHeight: max(0, radius - 1.5), transform: nil)
        ring.isHidden = !outline
        CATransaction.commit()
        applyMirroring()
        window?.invalidateShadow()
    }

    /// Mirroring is a picture flip on our own layer (the camera itself is never re-configured).
    private func applyMirroring() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        CATransaction.commit()
    }
}
