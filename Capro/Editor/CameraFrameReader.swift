@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation

/// Reads camera.mov frames directly for playback and export (the same file the paused preview uses).
/// Reading forward is cheap: it keeps one reader open and only restarts after a seek.
/// Used only from one compositor's own queue (not thread-safe on purpose).
final class CameraFrameReader {
    private let track: AVAssetTrack
    private let asset: AVAsset?          // strong: track.asset is only a weak reference
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var current: (pts: Double, buffer: CVPixelBuffer)?
    private var pending: (pts: Double, buffer: CVPixelBuffer)?
    private var finished = false

    init(track: AVAssetTrack) {
        self.track = track
        self.asset = track.asset
    }

    /// The camera picture to show at `t` seconds of camera.mov (nil before it starts or after it ends).
    func frame(at t: Double) -> CVPixelBuffer? {
        guard t >= 0 else { return nil }
        let behind = current.map { t < $0.pts - 0.05 } ?? false
        // Past the end of camera.mov (the camera stops a moment before the screen): just keep the last
        // picture. Before, this re-opened the file on EVERY frame, which made the end of videos lag.
        if finished && !behind, let current, t >= current.pts { return current.buffer }
        let farAhead = !finished && (current.map { t > $0.pts + 1.0 } ?? false)
        if reader == nil || behind || farAhead || (finished && current == nil && t < lastRestartTime) {
            restart(at: t)
        }
        while true {
            if pending == nil { pending = readNext() }
            guard let next = pending else { break }
            if next.pts <= t + 0.001 { current = next; pending = nil } else { break }
        }
        return current?.buffer
    }

    private var lastRestartTime = Double.infinity

    private func restart(at t: Double) {
        lastRestartTime = t
        reader?.cancelReading()
        reader = nil; output = nil; current = nil; pending = nil; finished = false
        guard let asset, let newReader = try? AVAssetReader(asset: asset) else { return }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,   // no conversion; Core Image reads YUV
        ])
        out.alwaysCopiesSampleData = false
        var ok = false
        let problem = ObjCExceptionCatcher.catching {
            guard newReader.canAdd(out) else { return }
            newReader.add(out)
            newReader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, t - 0.25), preferredTimescale: 600),
                                              duration: .positiveInfinity)
            ok = newReader.startReading()
        }
        guard problem == nil, ok else { return }
        reader = newReader
        output = out
    }

    private func readNext() -> (pts: Double, buffer: CVPixelBuffer)? {
        guard let reader, let output, reader.status == .reading else { finished = true; return nil }
        while true {
            var sample: CMSampleBuffer?
            if ObjCExceptionCatcher.catching({ sample = output.copyNextSampleBuffer() }) != nil { finished = true; return nil }
            guard let sample else { finished = true; return nil }
            if let buffer = sample.imageBuffer {
                return (sample.presentationTimeStamp.seconds, buffer)
            }
        }
    }
}

extension CameraFrameReader: @unchecked Sendable {}
