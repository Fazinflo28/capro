import AppKit
@preconcurrency import CoreMedia

/// Logs the cursor position (~120 times a second), every mouse click, and where the
/// camera bubble is. Every timestamp comes from the same host clock that ScreenCaptureKit
/// uses for video frames, so events line up exactly with raw.mov. Pauses are removed on export.
final class MouseEventLogger {
    private struct RawMove { let host: Double; let point: CGPoint }
    private struct RawClick { let host: Double; let point: CGPoint; let button: MouseButton; let phase: ClickPhase }
    private struct RawBubble { let host: Double; let frame: CGRect }

    private let lock = NSLock()
    private var moves: [RawMove] = []
    private var clicks: [RawClick] = []
    private var bubbles: [RawBubble] = []

    private let pollQueue = DispatchQueue(label: "Capro.mousepoll", qos: .userInteractive)
    private var pollTimer: DispatchSourceTimer?
    private var lastPoint: CGPoint?          // only touched on pollQueue
    private var globalMonitor: Any?
    private var localMonitor: Any?

    /// Current time on the host clock, in seconds (same clock as video timestamps).
    static func hostNow() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    /// Cursor position in global screen points, top-left origin (CoreGraphics style).
    static func cursorLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    /// Call on the main thread.
    func start() {
        lock.lock(); moves.removeAll(); clicks.removeAll(); bubbles.removeAll(); lock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.poll() }
        pollTimer = timer
        timer.resume()

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp,
                                           .rightMouseDown, .rightMouseUp,
                                           .otherMouseDown, .otherMouseUp]
        // Clicks in other apps
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.record(event)
        }
        // Clicks inside Capro itself
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.record(event)
            return event
        }
    }

    /// Call on the main thread.
    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    /// After a pause: log the cursor again even if it has not moved.
    func forceNextSample() {
        pollQueue.async { self.lastPoint = nil }
    }

    /// Log where the camera bubble is right now (global CG points).
    func recordBubble(_ frame: CGRect) {
        let sample = RawBubble(host: Self.hostNow(), frame: frame)
        lock.lock(); bubbles.append(sample); lock.unlock()
    }

    private func poll() {
        guard let point = Self.cursorLocation() else { return }
        if point == lastPoint { return }
        lastPoint = point
        let sample = RawMove(host: Self.hostNow(), point: point)
        lock.lock(); moves.append(sample); lock.unlock()
    }

    private func record(_ event: NSEvent) {
        let host = Self.hostNow()
        guard let point = event.cgEvent?.location ?? Self.cursorLocation() else { return }
        let button: MouseButton
        let phase: ClickPhase
        switch event.type {
        case .leftMouseDown: button = .left; phase = .down
        case .leftMouseUp: button = .left; phase = .up
        case .rightMouseDown: button = .right; phase = .down
        case .rightMouseUp: button = .right; phase = .up
        case .otherMouseDown: button = .other; phase = .down
        case .otherMouseUp: button = .other; phase = .up
        default: return
        }
        lock.lock()
        clicks.append(RawClick(host: host, point: point, button: button, phase: phase))
        lock.unlock()
    }

    /// Converts everything to "seconds since first video frame" (pauses removed) and "video pixels".
    /// `videoStartOutput` is the first video frame's time on the output timeline.
    func export(timeline: RecordingTimeline, videoStartOutput: Double,
                captureFrame: CGRect, pixelsPerPoint: Double, videoSize: CGSize) -> EventsFile {
        lock.lock()
        let allMoves = moves
        let allClicks = clicks
        let allBubbles = bubbles
        lock.unlock()

        func px(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        func toVideo(_ p: CGPoint) -> (Double, Double) {
            (px(Double(p.x - captureFrame.minX) * pixelsPerPoint),
             px(Double(p.y - captureFrame.minY) * pixelsPerPoint))
        }
        /// nil = during a pause, or before the video started
        func toTime(_ host: Double) -> Double? {
            guard let out = timeline.outputSeconds(forHost: host) else { return nil }
            let t = out - videoStartOutput
            return t < 0 ? nil : (t * 10_000).rounded() / 10_000
        }
        func isBeforeStart(_ host: Double) -> Bool {
            guard let out = timeline.outputSeconds(forHost: host) else { return false }
            return out < videoStartOutput
        }

        var outMoves: [MouseSample] = []
        // Where the cursor was when the video started
        if let before = allMoves.last(where: { isBeforeStart($0.host) }) {
            let (x, y) = toVideo(before.point)
            outMoves.append(MouseSample(t: 0, x: x, y: y))
        }
        for m in allMoves {
            guard let t = toTime(m.host) else { continue }
            let (x, y) = toVideo(m.point)
            outMoves.append(MouseSample(t: t, x: x, y: y))
        }

        let outClicks: [ClickEvent] = allClicks.compactMap { c in
            guard let t = toTime(c.host) else { return nil }
            let (x, y) = toVideo(c.point)
            return ClickEvent(t: t, x: x, y: y, button: c.button, phase: c.phase)
        }

        var outBubbles: [BubbleSample] = []
        func bubbleSample(_ b: RawBubble, t: Double) -> BubbleSample {
            let (x, y) = toVideo(b.frame.origin)
            return BubbleSample(t: t, x: x, y: y,
                                width: px(Double(b.frame.width) * pixelsPerPoint),
                                height: px(Double(b.frame.height) * pixelsPerPoint))
        }
        if let before = allBubbles.last(where: { isBeforeStart($0.host) }) {
            outBubbles.append(bubbleSample(before, t: 0))
        }
        for b in allBubbles {
            guard let t = toTime(b.host) else { continue }
            outBubbles.append(bubbleSample(b, t: t))
        }

        return EventsFile(videoWidth: Int(videoSize.width),
                          videoHeight: Int(videoSize.height),
                          moves: outMoves,
                          clicks: outClicks,
                          cameraBubble: outBubbles)
    }
}
