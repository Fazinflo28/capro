@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation

/// Writes camera frames to camera.mov (H.264). Respects pauses through the shared timeline.
final class CameraWriter {
    struct Health {
        var frames: Int
        var secondsSinceLastFrame: TimeInterval
        var failure: Error?
    }

    let url: URL
    private let timeline: RecordingTimeline
    private let queue = DispatchQueue(label: "Capro.camera.writer", qos: .userInitiated)

    // Only touched on `queue`
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var firstOut: CMTime = .invalid
    private var lastOut: CMTime = .invalid
    private var frames = 0
    private var lastFrameDate = Date()
    private var stopping = false
    private var failure: Error?
    private var size: CGSize = .zero

    init(url: URL, timeline: RecordingTimeline) {
        self.url = url
        self.timeline = timeline
    }

    /// Called from the camera's own queue.
    func append(_ sampleBuffer: CMSampleBuffer, hostPTS: CMTime) {
        let box = UncheckedBox(sampleBuffer)      // safe: the buffer is only read on `queue`
        queue.async { self.appendOnQueue(box.value, hostPTS: hostPTS) }
    }

    private func appendOnQueue(_ sampleBuffer: CMSampleBuffer, hostPTS: CMTime) {
        guard !stopping, failure == nil, let pixelBuffer = sampleBuffer.imageBuffer else { return }
        guard let out = timeline.outputTime(forHost: hostPTS) else { return }   // paused

        if writer == nil {
            var setupError: Error?
            let problem = ObjCExceptionCatcher.catching {
                do {
                    try self.setUp(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
                    self.writer?.startSession(atSourceTime: out)
                } catch { setupError = error }
            }
            if let problem { failure = RecorderError.setup("camera.mov: \(problem)"); return }
            if let setupError { failure = setupError; return }
            firstOut = out
        }
        guard let writer, let input, let adaptor else { return }
        if writer.status == .failed {
            failure = RecorderError.writerFailed("camera.mov: \(writer.error?.localizedDescription ?? "unknown error")")
            return
        }
        if lastOut.isValid && out <= lastOut { return }
        guard input.isReadyForMoreMediaData else { return }
        var appended = false
        if let problem = ObjCExceptionCatcher.catching({ appended = adaptor.append(pixelBuffer, withPresentationTime: out) }) {
            failure = RecorderError.writerFailed("camera.mov: \(problem)")
            return
        }
        if appended {
            lastOut = out
            frames += 1
            if frames == 1 { ErrorLog.shared.note("camera.mov: first camera frame saved (\(Int(size.width))×\(Int(size.height)))") }
            lastFrameDate = Date()
        } else {
            failure = RecorderError.writerFailed("camera.mov: \(writer.error?.localizedDescription ?? "a frame could not be added")")
        }
    }

    private func setUp(width: Int, height: Int) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(3_000_000, width * height * 3),   // ~3 Mbps at 720p: sharp bubble, ~1.4 GB per hour
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw RecorderError.setup("Camera video settings were not accepted.") }
        writer.add(input)
        // The adaptor MUST be made before startWriting(), otherwise AVFoundation throws and no camera frame is saved.
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.startWriting() else {
            throw RecorderError.setup("camera.mov could not start: \(writer.error?.localizedDescription ?? "unknown")")
        }
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.size = CGSize(width: width, height: height)
    }

    func health() -> Health {
        queue.sync {
            Health(frames: frames, secondsSinceLastFrame: Date().timeIntervalSince(lastFrameDate), failure: failure)
        }
    }

    /// Treat "now" as the last frame time (used right after resuming from a pause).
    func resetStallClock() {
        queue.async { self.lastFrameDate = Date() }
    }

    struct Result {
        var firstOutputSeconds: Double
        var width: Int
        var height: Int
        var frames: Int
    }

    /// Finishes camera.mov. Never takes longer than `RecordingSession.finishTimeout`.
    func finish() async -> Swift.Result<Result, Error> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Swift.Result<Result, Error>, Never>) in
            queue.async {
                self.stopping = true
                guard let writer = self.writer, let input = self.input, writer.status == .writing, self.frames > 0 else {
                    self.writer?.cancelWriting()
                    continuation.resume(returning: .failure(self.failure ?? RecorderError.setup("The camera never sent a picture.")))
                    return
                }
                let result = Result(firstOutputSeconds: self.firstOut.seconds,
                                    width: Int(self.size.width), height: Int(self.size.height),
                                    frames: self.frames)
                _ = ObjCExceptionCatcher.catching { input.markAsFinished() }
                let once = OnceFlag()
                let writerBox = UncheckedBox(writer)
                writer.finishWriting {
                    guard once.claim() else { return }
                    let writer = writerBox.value
                    if writer.status == .completed {
                        continuation.resume(returning: .success(result))
                    } else {
                        continuation.resume(returning: .failure(RecorderError.writerFailed(
                            "camera.mov: \(writer.error?.localizedDescription ?? "could not be finished")")))
                    }
                }
                self.queue.asyncAfter(deadline: .now() + RecordingSession.finishTimeout) {
                    guard once.claim() else { return }
                    continuation.resume(returning: .failure(RecorderError.finishTimedOut))
                }
            }
        }
    }
}
