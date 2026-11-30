@preconcurrency import AVFoundation
import CoreImage
import Foundation

/// While the video is paused and you drag a slider, this draws the current frame directly
/// (instead of making the video player reload), so changes appear instantly and smoothly.
/// Requests are coalesced: if you drag faster than it can draw, it simply draws the latest one.
@MainActor
final class StillPreview: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var visible = false

    var rawURL: URL?
    var cameraURL: URL?
    var cameraOffset: Double = 0

    private var frameTime: Double = -1
    private var screen: CIImage?
    private var camera: CIImage?
    private var loading = false
    private var rendering = false
    private var pending: (snapshot: RenderSnapshot, time: Double, size: CGSize)?
    private let queue = DispatchQueue(label: "Capro.still", qos: .userInteractive)
    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])   // CIContext is thread-safe

    /// Forget the cached frame (after seeking, trimming, or when playback starts).
    func invalidate() {
        frameTime = -1
        screen = nil
        camera = nil
        visible = false
        pending = nil
    }

    func hide() { visible = false }

    func request(snapshot: RenderSnapshot, sourceTime t: Double, size: CGSize) {
        pending = (snapshot, t, size)
        if screen == nil || abs(t - frameTime) > 0.001 {
            loadFrames(at: t)
        } else {
            drawIfIdle()
        }
    }

    private func loadFrames(at t: Double) {
        guard !loading, let rawURL else { return }
        loading = true
        let camURL = cameraURL
        let camTime = t - cameraOffset
        Task {
            let screenImage = await Self.frame(url: rawURL, time: t)
            var cameraImage: CIImage?
            if let camURL, camTime >= 0 { cameraImage = await Self.frame(url: camURL, time: camTime) }
            self.loading = false
            guard let screenImage else { return }
            self.screen = screenImage
            self.camera = cameraImage
            self.frameTime = t
            // If the playhead moved while loading, load again for the newest time.
            if let p = self.pending, abs(p.time - t) > 0.001 { self.loadFrames(at: p.time) } else { self.drawIfIdle() }
        }
    }

    private func drawIfIdle() {
        guard !rendering, let job = pending, let screen else { return }
        pending = nil
        rendering = true
        let cam = camera
        queue.async {
            let rect = CGRect(origin: .zero, size: job.size)
            let ci = FrameRenderer.render(screenImage: screen, cameraImage: cam, sourceTime: job.time,
                                          outputSize: job.size, snapshot: job.snapshot)
            let cg = Self.context.createCGImage(ci, from: rect)
            Task { @MainActor in
                self.rendering = false
                if let cg {
                    self.image = cg
                    self.visible = true
                }
                self.drawIfIdle()      // draw the newest request, if one came in meanwhile
            }
        }
    }

    private static func frame(url: URL, time: Double) async -> CIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        guard let result = try? await generator.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600)) else {
            return nil
        }
        return CIImage(cgImage: result.image)
    }
}

extension StillPreview: @unchecked Sendable {}
