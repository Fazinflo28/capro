import AppKit
import SwiftUI

/// Bottom timeline: ruler · clip (with sound wave + trim handles) · zoom blocks · playhead.
struct TimelineView: View {
    @ObservedObject var model: EditorModel

    private let rulerHeight: CGFloat = 22
    private let clipY: CGFloat = 30
    private let clipHeight: CGFloat = 54
    private let zoomY: CGFloat = 94
    private let zoomHeight: CGFloat = 40
    private let sidePad: CGFloat = 16

    @State private var pinchStart: Double?

    var body: some View {
        GeometryReader { geo in
            let visible = max(geo.size.width - sidePad * 2, 100)
            let pps = visible / CGFloat(max(model.duration, 0.1)) * CGFloat(model.timelineZoom)
            let total = max(visible, CGFloat(model.duration) * pps)

            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    TimeRuler(duration: model.duration, pps: pps)
                        .frame(width: total, height: rulerHeight)
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { v in model.seek(toSource: Double(v.location.x / pps)) })

                    // Zoom lane background (double-click to add a zoom)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.025))
                        .frame(width: total, height: zoomHeight)
                        .overlay(alignment: .leading) {
                            if model.state.zooms.isEmpty {
                                Text("Double-click here to add a zoom")
                                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 10)
                            }
                        }
                        .offset(y: zoomY)
                        .gesture(SpatialTapGesture(count: 2).onEnded { v in model.addZoom(at: Double(v.location.x / pps)) })

                    // The clip, split into pieces (deleted pieces show as dashed gaps you can restore)
                    ForEach(model.segments) { seg in
                        SegmentView(model: model, segment: seg, pps: pps, height: clipHeight,
                                    selected: model.selectedClipID == seg.id)
                            .offset(x: CGFloat(seg.start) * pps, y: clipY)
                    }
                    trimHandles(pps: pps)

                    ForEach(model.state.zooms) { zoom in
                        ZoomBlockView(model: model, zoom: zoom, pps: pps, height: zoomHeight,
                                      selected: model.selectedZoomID == zoom.id)
                            .offset(x: CGFloat(zoom.start) * pps, y: zoomY)
                    }

                    Playhead(model: model, clock: model.clock, pps: pps, height: zoomY + zoomHeight + 6)
                }
                .frame(width: total, height: zoomY + zoomHeight + 8, alignment: .topLeading)
                .padding(.horizontal, sidePad)
                .padding(.top, 10)
            }
            .scrollIndicators(.visible)
            // Trackpad pinch: spread two fingers = zoom in (see every frame), pinch = zoom out (whole recording).
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        if pinchStart == nil { pinchStart = model.timelineZoom }
                        model.setTimelineZoom((pinchStart ?? 1) * Double(value.magnification))
                    }
                    .onEnded { _ in pinchStart = nil }
            )
        }
    }

    // MARK: Trim handles at the outer edges of the clip

    private func trimHandles(pps: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            TrimHandle { dx in
                let new = model.trimStart + Double(dx / pps)
                model.state.settings.trimStart = min(max(0, new), model.trimEnd - 0.5)
            }
            .offset(x: CGFloat(model.trimStart) * pps - 2, y: clipY + (clipHeight - 28) / 2)
            TrimHandle { dx in
                let new = model.trimEnd + Double(dx / pps)
                model.state.settings.trimEnd = min(max(model.trimStart + 0.5, new), model.duration)
            }
            .offset(x: CGFloat(model.trimEnd) * pps - 12, y: clipY + (clipHeight - 28) / 2)
        }
    }
}

/// One piece of the clip. Click to select (then ⌫ or "Delete" removes it). Deleted pieces can be restored.
struct SegmentView: View {
    @ObservedObject var model: EditorModel
    let segment: ClipSegment
    let pps: CGFloat
    let height: CGFloat
    let selected: Bool

    var body: some View {
        let width = max(CGFloat(segment.duration) * pps - 2, 4)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if segment.removed {
                shape
                    .strokeBorder(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .background(shape.fill(Color.white.opacity(0.02)))
                    .overlay {
                        if width > 90 {
                            Label("Deleted · click to restore", systemImage: "arrow.uturn.backward")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(shape)
                    .onTapGesture { model.restoreClip(segment) }
                    .help("Click to bring this piece back")
            } else {
                ZStack {
                    shape.fill(Theme.accentSoft)
                    WaveformShape(peaks: model.waveform,
                                  startFraction: segment.start / max(model.duration, 0.01),
                                  endFraction: segment.end / max(model.duration, 0.01))
                        .fill(Theme.accent.opacity(0.75))
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                    if width > 60 {
                        VStack(spacing: 1) {
                            Text("Clip").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                            Text(String(format: "%.2fs", segment.duration)).font(.system(size: 11, weight: .bold))
                        }
                    }
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(selected ? Color.white : Theme.accent.opacity(0.5), lineWidth: selected ? 1.5 : 1))
                .contentShape(shape)
                .onTapGesture {
                    model.selectedClipID = segment.id
                    model.seek(toSource: max(segment.start, min(model.currentTime, segment.end)))
                }
                .contextMenu {
                    Button { model.splitAtPlayhead() } label: { Label("Split at Playhead", systemImage: "scissors") }
                    Button(role: .destructive) { model.deleteClip(segment) } label: { Label("Delete This Piece", systemImage: "trash") }
                    if model.state.settings.splits.contains(where: { abs($0 - segment.start) < 0.01 }) {
                        Button { model.removeSplit(at: segment.start) } label: { Label("Join with Piece Before", systemImage: "arrow.left.and.right.square") }
                    }
                }
                .help("Click to select · ⌘B splits at the playhead · ⌫ deletes the selected piece")
            }
        }
        .frame(width: width, height: height)
        .animation(Theme.spring, value: selected)
    }
}

/// Ticks and mm:ss labels.
struct TimeRuler: View {
    let duration: Double
    let pps: CGFloat

    var body: some View {
        Canvas { context, size in
            let steps: [Double] = [0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300]
            let major = steps.first { CGFloat($0) * pps >= 90 } ?? 600
            let minor = major / 5
            var t = 0.0
            while t <= duration + 0.0001 {
                let x = CGFloat(t) * pps
                let isMajor = abs((t / major).rounded() - t / major) < 0.0001
                var path = Path()
                path.move(to: CGPoint(x: x, y: isMajor ? size.height - 9 : size.height - 4))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(.white.opacity(isMajor ? 0.4 : 0.15)), lineWidth: 1)
                if isMajor {
                    let label = String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60)
                    context.draw(Text(label).font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary),
                                 at: CGPoint(x: x + 3, y: 6), anchor: .leading)
                }
                t += minor
            }
        }
    }
}

/// Mirror-image bars of the sound wave.
struct WaveformShape: Shape {
    let peaks: [Float]
    let startFraction: Double
    let endFraction: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard peaks.count > 1, endFraction > startFraction else {
            path.addRect(CGRect(x: rect.minX, y: rect.midY - 0.5, width: rect.width, height: 1))
            return path
        }
        let first = Int(Double(peaks.count) * startFraction)
        let last = min(peaks.count, max(first + 1, Int(Double(peaks.count) * endFraction)))
        let slice = peaks[first..<last]
        let barCount = max(1, Int(rect.width / 3))
        let per = max(1, slice.count / barCount)
        var x = rect.minX
        var i = slice.startIndex
        while i < slice.endIndex {
            let chunk = slice[i..<min(i + per, slice.endIndex)]
            let v = CGFloat(chunk.max() ?? 0)
            let h = max(1.5, v * rect.height)
            path.addRoundedRect(in: CGRect(x: x, y: rect.midY - h / 2, width: 2, height: h), cornerSize: CGSize(width: 1, height: 1))
            x += rect.width / CGFloat(max(1, slice.count / per))
            i += per
        }
        return path
    }
}

/// Grab handle at the clip edges to trim the start or end.
struct TrimHandle: View {
    let onDrag: (CGFloat) -> Void
    @State private var last: CGFloat = 0
    @State private var hovering = false

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Theme.lilac.opacity(hovering ? 0.95 : 0.6))
            .frame(width: 6, height: 28)
            .padding(.horizontal, 4)
            .contentShape(Rectangle().inset(by: -6))
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    onDrag(v.translation.width - last)
                    last = v.translation.width
                }
                .onEnded { _ in last = 0 })
            .help("Drag to trim")
    }
}

/// One zoom block: drag to move, drag edges to resize, click to edit, right-click for more.
struct ZoomBlockView: View {
    @ObservedObject var model: EditorModel
    let zoom: ZoomBlock
    let pps: CGFloat
    let height: CGFloat
    let selected: Bool

    @State private var dragOrigin: ZoomBlock?
    @State private var hovering = false

    var body: some View {
        let width = max(CGFloat(zoom.duration) * pps, 14)
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: selected ? [Theme.violet, Theme.indigo] : [Theme.indigo.opacity(0.85), Theme.plum],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if width > 60 {
                VStack(spacing: 1) {
                    Text("Zoom").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    HStack(spacing: 3) {
                        Image(systemName: zoom.followCursor ? "cursorarrow" : "scope").font(.system(size: 9))
                        Text(String(format: "%.1fx  %.2fs", zoom.scale, zoom.duration)).font(.system(size: 10.5, weight: .bold))
                    }
                }
                .foregroundStyle(.white)
            }
            HStack {
                edgeHandle(left: true)
                Spacer()
                edgeHandle(left: false)
            }
        }
        .frame(width: width, height: height)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(selected ? Color.white.opacity(0.85) : Theme.lilac.opacity(0.35), lineWidth: selected ? 1.5 : 1))
        .scaleEffect(hovering && !selected ? 1.02 : 1)
        .onHover { hovering = $0 }
        .animation(Theme.spring, value: selected)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onTapGesture { model.selectedZoomID = zoom.id }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                let origin = dragOrigin ?? zoom
                if dragOrigin == nil { dragOrigin = zoom; model.selectedZoomID = zoom.id }
                let dt = Double(v.translation.width / pps)
                let length = origin.duration
                let start = min(max(0, origin.start + dt), model.duration - length)
                model.updateZoom(zoom.id) { $0.start = start; $0.end = start + length }
            }
            .onEnded { _ in dragOrigin = nil })
        .contextMenu {
            Button { model.updateZoom(zoom.id) { $0.followCursor.toggle() } } label: {
                Label(zoom.followCursor ? "Switch to Manual" : "Switch to Auto (follow cursor)", systemImage: "arrow.triangle.2.circlepath")
            }
            Button { model.applyZoomLevelToAll(zoom.scale) } label: { Label("Apply level to all zooms", systemImage: "square.stack.3d.up") }
            Divider()
            Button(role: .destructive) { model.deleteZoom(zoom.id) } label: { Label("Delete Zoom", systemImage: "trash") }
        }
        .help("Drag to move · drag the edges to change length · click to edit")
    }

    private func edgeHandle(left: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(hovering ? 0.35 : 0.001))
            .frame(width: 5)
            .padding(.vertical, 8)
            .contentShape(Rectangle().inset(by: -4))
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let origin = dragOrigin ?? zoom
                    if dragOrigin == nil { dragOrigin = zoom }
                    let dt = Double(v.translation.width / pps)
                    model.updateZoom(zoom.id) { block in
                        if left { block.start = min(origin.start + dt, origin.end - 0.3) }
                        else { block.end = max(origin.end + dt, origin.start + 0.3) }
                    }
                }
                .onEnded { _ in dragOrigin = nil })
    }
}

/// The vertical line showing the current time. Drag the knob to scrub.
struct Playhead: View {
    let model: EditorModel
    @ObservedObject var clock: PlaybackClock
    let pps: CGFloat
    let height: CGFloat
    @State private var dragStartTime: Double?

    var body: some View {
        let x = CGFloat(clock.time) * pps
        ZStack(alignment: .top) {
            Rectangle()
                .fill(Theme.lilac)
                .frame(width: 2, height: height)
            Capsule()
                .fill(Theme.lilac)
                .frame(width: 12, height: 18)
                .overlay(Capsule().strokeBorder(.white.opacity(0.8)))
        }
        .frame(width: 14)
        .contentShape(Rectangle())
        .offset(x: x - 7)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                let start = dragStartTime ?? model.currentTime
                if dragStartTime == nil { dragStartTime = start; model.player.pause() }
                model.seek(toSource: start + Double(v.translation.width / pps))
            }
            .onEnded { _ in dragStartTime = nil })
        .allowsHitTesting(true)
    }
}
