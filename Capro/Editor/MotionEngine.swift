import CoreGraphics
import Foundation

/// Everything that moves, pre-computed for every frame (60 per second) of raw.mov.
struct MotionTrack {
    static let fps: Double = 60

    var cursor: [CGPoint] = []          // smoothed cursor, video pixels (top-left origin)
    var cursorAlpha: [CGFloat] = []     // 0…1 (fades out when idle)
    var cursorTilt: [CGFloat] = []      // radians, + = leaning right (moving right)
    var zoomScale: [CGFloat] = []       // 1 = no zoom
    var zoomCenter: [CGPoint] = []      // video pixels (top-left origin)
    var zoomAmount: [CGFloat] = []      // 0…1, how "zoomed in" we are (for camera behaviour)
    var clicks: [(t: Double, p: CGPoint)] = []

    var frameCount: Int { zoomScale.count }

    func index(_ t: Double) -> Int {
        guard frameCount > 0 else { return 0 }
        return min(max(0, Int((t * Self.fps).rounded())), frameCount - 1)
    }

    static let empty = MotionTrack()
}

/// The maths behind the "Screen Studio look": click grouping, critically-damped springs,
/// cursor follow and idle fading. Pure functions, no UI.
enum MotionEngine {

    // MARK: Auto zoom

    /// Groups clicks that happen close in time and space; one zoom block per group.
    static func autoZooms(events: EventsFile, settings: RenderSettings, duration: Double) -> [ZoomBlock] {
        let w = Double(max(events.videoWidth, 1)), h = Double(max(events.videoHeight, 1))
        let hold = min(max(settings.zoomHold, 0.3), 10)
        let downs = events.clicks.filter { $0.phase == .down && $0.t >= 0 && $0.t <= duration }
            .sorted { $0.t < $1.t }
        // Clicks closer together than "Stay zoomed" share one zoom (the view pans between them);
        // clicks further apart get their own zoom (it zooms back out in between).
        var groups: [[ClickEvent]] = []
        for click in downs {
            if var last = groups.last, let prev = last.last, click.t - prev.t <= hold {
                last.append(click)
                groups[groups.count - 1] = last
            } else {
                groups.append([click])
            }
        }
        let lead = 0.35       // start zooming in just before the click
        var blocks: [ZoomBlock] = groups.map { group in
            let cx = group.map(\.x).reduce(0, +) / Double(group.count)
            let cy = group.map(\.y).reduce(0, +) / Double(group.count)
            return ZoomBlock(start: max(0, group.first!.t - lead),
                             end: min(duration, group.last!.t + hold),
                             scale: settings.defaultZoom,
                             centerX: min(max(cx / w, 0), 1), centerY: min(max(cy / h, 0), 1),
                             isAuto: true, followCursor: true)
        }
        blocks.sort { $0.start < $1.start }
        var merged: [ZoomBlock] = []
        for b in blocks {
            if var last = merged.last, b.start < last.end {      // only real overlaps are joined
                last.end = max(last.end, b.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(b)
            }
        }
        return merged.filter { $0.duration > 0.3 }
    }

    // MARK: Build all per-frame motion

    /// `fillAspect`: when the screen is cropped to fill a vertical / square frame, that frame's
    /// width/height. The view then follows the cursor even without a zoom.
    static func build(events: EventsFile, zooms: [ZoomBlock], settings: RenderSettings,
                      duration: Double, videoSize: CGSize, fillAspect: Double? = nil) -> MotionTrack {
        let followAlways = fillAspect != nil
        let fps = MotionTrack.fps
        let count = max(1, Int((duration * fps).rounded(.up)) + 1)
        let dt = 1 / fps
        let W = videoSize.width, H = videoSize.height
        var track = MotionTrack()
        track.cursor.reserveCapacity(count)
        track.cursorAlpha.reserveCapacity(count)
        track.zoomScale.reserveCapacity(count)
        track.zoomCenter.reserveCapacity(count)
        track.zoomAmount.reserveCapacity(count)
        track.clicks = events.clicks.filter { $0.phase == .down }.map { ($0.t, CGPoint(x: $0.x, y: $0.y)) }

        let moves = events.moves.sorted { $0.t < $1.t }
        var moveIndex = 0
        var lastMoveTime = 0.0
        let clickTimes = track.clicks.map(\.t)
        var clickIndex = 0

        // Springs (critically damped): cursor glide, zoom scale, zoom center
        // Cursor glide: tension/friction spring (Molasses / Default / Gentle / Stiff / Custom)
        var cursorSpringX = TensionSpring(tension: settings.cursorTension, friction: settings.cursorFriction)
        var cursorSpringY = TensionSpring(tension: settings.cursorTension, friction: settings.cursorFriction)
        var tiltSpring = TensionSpring(tension: 170, friction: 26)
        let zoomResponse = 0.95 - settings.zoomSpeed * 0.6
        var scaleSpring = SpringValue(response: zoomResponse)
        var centerSpring = SpringPoint(response: zoomResponse * 0.7)

        let start = moves.first.map { CGPoint(x: $0.x, y: $0.y) } ?? CGPoint(x: W / 2, y: H / 2)
        cursorSpringX.reset(start.x)
        cursorSpringY.reset(start.y)
        let pointsPerPixel = W > 0 ? 1440 / W : 0.5      // tilt feels the same on any screen size
        scaleSpring.reset(1)
        centerSpring.reset(CGPoint(x: W / 2, y: H / 2))
        let maxScale = CGFloat(max(1.01, zooms.map(\.scale).max() ?? settings.defaultZoom))
        var followTarget: CGPoint?
        // Zooms that have started and not ended yet, kept as we walk forward. Before, every frame filtered the
        // whole zoom list (432,000 frames × every zoom for a 2-hour recording, on each slider move).
        let sortedZooms = zooms.sorted { $0.start < $1.start }
        var nextZoom = 0
        var liveZooms: [ZoomBlock] = []

        for i in 0..<count {
            let t = Double(i) * dt

            // Raw cursor at t (linear between samples)
            while moveIndex + 1 < moves.count && moves[moveIndex + 1].t <= t { moveIndex += 1 }
            var raw = start
            if !moves.isEmpty {
                let a = moves[moveIndex]
                if moveIndex + 1 < moves.count, moves[moveIndex].t <= t {
                    let b = moves[moveIndex + 1]
                    let f = (t - a.t) / max(b.t - a.t, 0.0001)
                    raw = CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                } else {
                    raw = CGPoint(x: a.x, y: a.y)
                }
                if a.t <= t { lastMoveTime = max(lastMoveTime, a.t) }
            }
            while clickIndex < clickTimes.count && clickTimes[clickIndex] <= t {
                lastMoveTime = max(lastMoveTime, clickTimes[clickIndex])
                clickIndex += 1
            }

            let previousCursor = CGPoint(x: cursorSpringX.value, y: cursorSpringY.value)
            let cursor: CGPoint
            if settings.cursorSmoothingOn {
                cursor = CGPoint(x: cursorSpringX.step(to: raw.x, dt: dt), y: cursorSpringY.step(to: raw.y, dt: dt))
            } else {
                cursorSpringX.reset(raw.x); cursorSpringY.reset(raw.y)
                cursor = raw
            }
            track.cursor.append(cursor)
            // Tilt: lean into horizontal movement (max ~16°), smoothed so it never twitches
            let vx = (cursor.x - previousCursor.x) / CGFloat(dt) * pointsPerPixel
            let targetTilt = settings.cursorTilt ? max(-0.28, min(0.28, vx / 2600 * 0.28)) : 0
            track.cursorTilt.append(tiltSpring.step(to: targetTilt, dt: dt))
            // Where the cursor is heading (used to pan a little ahead of it)
            let lead = CGPoint(x: cursor.x + (cursor.x - previousCursor.x) / CGFloat(dt) * 0.12,
                               y: cursor.y + (cursor.y - previousCursor.y) / CGFloat(dt) * 0.12)

            // Idle fade
            var alpha: CGFloat = 1
            if settings.hideIdleCursor {
                let idle = t - lastMoveTime - settings.idleSeconds
                alpha = CGFloat(min(max(1 - idle / 0.35, 0), 1))
            }
            track.cursorAlpha.append(alpha)

            // Zoom target
            while nextZoom < sortedZooms.count && sortedZooms[nextZoom].start <= t {
                liveZooms.append(sortedZooms[nextZoom])
                nextZoom += 1
            }
            if !liveZooms.isEmpty { liveZooms.removeAll { $0.end <= t } }
            let active = liveZooms.max { $0.scale < $1.scale }
            let targetScale = CGFloat(active?.scale ?? 1)
            var targetCenter = followAlways ? cursor : centerSpring.value
            if followAlways { targetCenter = lead }
            var following = followAlways
            if let active {
                following = active.followCursor || followAlways
                targetCenter = active.followCursor
                    ? lead
                    : CGPoint(x: active.centerX * W, y: active.centerY * H)
            }
            let s = max(1, scaleSpring.step(to: targetScale, dt: dt))

            // Size of the visible part of the screen
            var baseW = W, baseH = H
            if let a = fillAspect.map({ CGFloat($0) }) {
                if a < W / H { baseW = H * a } else { baseH = W / a }
            }
            let halfW = baseW / (2 * s), halfH = baseH / (2 * s)

            // Smooth follow (no snapping):
            // 1. Dead zone: the view stays calm while the cursor moves around the middle of the view;
            //    it only starts gliding once the cursor leaves the middle ~40%.
            // 2. The TARGET is kept inside the screen, so the view eases into the edges and corners
            //    instead of hitting a wall and stopping dead.
            // 3. Near the edge of the view the glide gets gradually faster (never a jump), so the
            //    cursor does not leave the picture on fast moves.
            var boost: CGFloat = 1
            if following && (s > 1.01 || followAlways) {
                let current = centerSpring.value
                let mx = halfW * 0.4, my = halfH * 0.4
                var goal = followTarget ?? lead                // a new zoom starts centred on the cursor
                if lead.x > goal.x + mx { goal.x = lead.x - mx } else if lead.x < goal.x - mx { goal.x = lead.x + mx }
                if lead.y > goal.y + my { goal.y = lead.y - my } else if lead.y < goal.y - my { goal.y = lead.y + my }
                // Keep the goal reachable (inside the screen) so turning around near an edge reacts at once.
                goal.x = min(max(goal.x, halfW), W - halfW)
                goal.y = min(max(goal.y, halfH), H - halfH)
                followTarget = goal
                targetCenter = goal
                let rx = abs(cursor.x - current.x) / max(halfW, 1)
                let ry = abs(cursor.y - current.y) / max(halfH, 1)
                let edge = max(rx, ry)                       // 0 = middle, 1 = edge of the view
                boost = 1 + 2.2 * min(max((edge - 0.6) / 0.4, 0), 1)
            } else {
                followTarget = nil
            }
            targetCenter.x = min(max(targetCenter.x, halfW), W - halfW)
            targetCenter.y = min(max(targetCenter.y, halfH), H - halfH)
            var c = centerSpring.step(to: targetCenter, dt: dt, boost: boost)

            // While zooming in, the allowed area shrinks: glide along with it (stop pushing outward).
            if c.x < halfW || c.x > W - halfW || c.y < halfH || c.y > H - halfH {
                c.x = min(max(c.x, halfW), W - halfW)
                c.y = min(max(c.y, halfH), H - halfH)
                centerSpring.settle(at: c)
            }
            track.zoomScale.append(s)
            track.zoomCenter.append(c)
            track.zoomAmount.append(min(max((s - 1) / (maxScale - 1), 0), 1))
        }
        return track
    }
}

/// Critically damped spring for one number: smooth, no overshoot, no shaking.
struct SpringValue {
    var value: CGFloat = 0
    var velocity: CGFloat = 0
    let omega: CGFloat

    init(response: Double) { omega = CGFloat(2 * Double.pi / max(response, 0.01)) }

    mutating func reset(_ v: CGFloat) { value = v; velocity = 0 }

    mutating func step(to target: CGFloat, dt: Double, boost: CGFloat = 1) -> CGFloat {
        // Exact solution of the critically damped spring over dt (stable for any dt).
        let omega = self.omega * max(1, boost)
        let t = CGFloat(dt)
        let x0 = value - target
        let e = exp(-omega * t)
        let newX = (x0 + (velocity + omega * x0) * t) * e
        velocity = (velocity - omega * (velocity + omega * x0) * t) * e
        value = target + newX
        return value
    }
}

struct SpringPoint {
    private var x: SpringValue
    private var y: SpringValue

    init(response: Double) {
        x = SpringValue(response: response)
        y = SpringValue(response: response)
    }

    var value: CGPoint { CGPoint(x: x.value, y: y.value) }

    mutating func reset(_ p: CGPoint) { x.reset(p.x); y.reset(p.y) }

    /// Moves the spring to `p` without resetting its speed (used by the safe zone).
    mutating func setValue(_ p: CGPoint) { x.value = p.x; y.value = p.y }

    mutating func step(to p: CGPoint, dt: Double, boost: CGFloat = 1) -> CGPoint {
        CGPoint(x: x.step(to: p.x, dt: dt, boost: boost), y: y.step(to: p.y, dt: dt, boost: boost))
    }

    /// Puts the spring at `p` and removes any speed pushing past it (used at the screen edges).
    mutating func settle(at p: CGPoint) {
        if x.value != p.x { x.value = p.x; x.velocity = 0 }
        if y.value != p.y { y.value = p.y; y.velocity = 0 }
    }
}


/// Spring defined by tension + friction (mass 1), like the "Molasses / Default / Gentle / Stiff" styles.
/// x'' = -tension·(x - target) - friction·x'   — integrated in small steps so it is always stable.
struct TensionSpring {
    var value: CGFloat = 0
    var velocity: CGFloat = 0
    let tension: CGFloat
    let friction: CGFloat

    init(tension: Double, friction: Double) {
        self.tension = CGFloat(max(1, tension))
        self.friction = CGFloat(max(0.1, friction))
    }

    mutating func reset(_ v: CGFloat) { value = v; velocity = 0 }

    mutating func step(to target: CGFloat, dt: Double) -> CGFloat {
        let steps = 8
        let h = CGFloat(dt) / CGFloat(steps)
        for _ in 0..<steps {
            let accel = -tension * (value - target) - friction * velocity
            velocity += accel * h
            value += velocity * h
        }
        return value
    }

    /// Where the spring is over time when jumping from 0 to 1 (for the little graph in the panel).
    static func curve(tension: Double, friction: Double, seconds: Double = 1.2, samples: Int = 60) -> [CGFloat] {
        var s = TensionSpring(tension: tension, friction: friction)
        s.reset(0)
        var out: [CGFloat] = [0]
        let dt = seconds / Double(samples)
        for _ in 0..<samples { out.append(s.step(to: 1, dt: dt)) }
        return out
    }
}
