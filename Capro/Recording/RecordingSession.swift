@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import VideoToolbox

enum CaptureSource {
    case display(SCDisplay)
    case window(SCWindow)
}

struct RecordingRequest {
    var source: CaptureSource
    var microphone: AVCaptureDevice?
    var recordSystemAudio: Bool
    var recordCamera: Bool
    /// 60 = smoothest, 30 = lighter on the Mac (good for long recordings)
    var fps: Int32 = 60
    /// true = full Retina sharpness, false = 1 pixel per point (much lighter)
    var retina: Bool = true
    var folder: URL
    var timeline: RecordingTimeline
}

struct RecordingStats: Equatable {
    var framesWritten = 0
    var framesRepeated = 0
    var framesDropped = 0
    var micBuffers = 0
    var micDropped = 0
    var micPeak: Int = 0          // loudest sample seen (0…32767); 0 = pure silence
    var micRecentPeak: Int = 0    // loudest sample in the last second (for the live mic light)
    var systemAudioBuffers = 0
    var cameraFrames = 0
}

struct RecordingResult {
    var videoStartOutput: Double
    var durationSeconds: Double
    var stats: RecordingStats
    var videoSize: CGSize
    var captureFrame: CGRect
    var pixelsPerPoint: Double
    var hasMic: Bool
    var hasSystemAudio: Bool
    var audioTracks: [String]
    var camera: Result<CameraWriter.Result, Error>?
    /// Problems that did not stop the recording (camera or mic switched off part-way).
    var warnings: [String] = []
}

enum RecorderError: LocalizedError {
    case setup(String)
    case writerFailed(String)
    case streamStopped(String)
    case stalled(Int)
    case deviceStalled(String)
    case noFrames
    case finishTimedOut

    var errorDescription: String? {
        switch self {
        case .setup(let s): return "Could not set up the recording: \(s)"
        case .writerFailed(let s): return "Saving the video file failed: \(s)"
        case .streamStopped(let s): return "macOS stopped the screen capture: \(s)"
        case .stalled(let s): return "No new video frame was written for \(s) seconds, so the recording was stopped to keep your file safe."
        case .deviceStalled(let s): return s
        case .noFrames: return "Screen capture never delivered a picture, so there is nothing to save."
        case .finishTimedOut: return "Finishing the video file took longer than \(Int(RecordingSession.finishTimeout)) seconds and was stopped."
        }
    }
}

/// Records one display or window (ScreenCaptureKit, 60 fps, cursor hidden) into raw.mov
/// with up to two audio tracks (microphone, Mac system audio), plus camera.mov.
/// Supports pause / resume: paused time is removed from every track.
///
/// Threading: everything that touches the raw.mov writer happens on `queue`.
final class RecordingSession: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    var fps: Int32 { request.fps }
    static let stallTimeout: TimeInterval = 30
    static let finishTimeout: TimeInterval = 120

    let request: RecordingRequest
    private var timeline: RecordingTimeline { request.timeline }
    private let queue = DispatchQueue(label: "Capro.recorder", qos: .userInitiated)

    /// Called on the main thread if something goes wrong while recording.
    var onFatalError: ((Error) -> Void)?
    /// Called on the main thread when you stop the capture from macOS's own menu-bar control.
    var onUserStopped: (() -> Void)?
    /// Called on the main thread about once a second.
    var onStats: ((RecordingStats) -> Void)?

    private(set) var videoSize: CGSize = .zero
    private(set) var captureFrame: CGRect = .zero
    private(set) var pixelsPerPoint: Double = 2

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var micInput: AVAssetWriterInput?
    private var systemInput: AVAssetWriterInput?
    private var micSession: AVCaptureSession?
    private var cameraWriter: CameraWriter?
    private var tickTimer: DispatchSourceTimer?
    private var watchdog: Watchdog?

    // State below is only touched on `queue`.
    private var sessionStarted = false
    private var firstPTS: CMTime = .invalid      // output time of the first video frame
    private var lastPTS: CMTime = .invalid       // output time of the last video frame
    private var lastPixelBuffer: CVPixelBuffer?
    private var stats = RecordingStats()
    private var stopping = false
    private var failed = false
    private var tickCount = 0
    private var lastMicDate = Date()
    private var audioEnds: [ObjectIdentifier: CMTime] = [:]
    private var cameraGaveUp = false
    private var micGaveUp = false
    private var warnings: [String] = []
    private var lastResumeDate = Date()
    /// Copies screen frames on the GPU (hardware pixel transfer) instead of the processor.
    private var transfer: VTPixelTransferSession?
    /// Called on the main thread when the disk is nearly full: Capro stops and saves the recording.
    var onDiskFull: (() -> Void)?
    private var diskFullHandled = false

    init(request: RecordingRequest) {
        self.request = request
        super.init()
    }

    // MARK: - Start

    func start() async throws {
        // 1. What to capture
        let filter: SCContentFilter
        switch request.source {
        case .display(let display):
            let content = try await withTimeout(seconds: 10, what: "Listing screens") {
                try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            }
            // Leave Capro's own windows (main window, camera bubble, control bar) out of the recording.
            let mine = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            captureFrame = display.frame
        case .window(let window):
            filter = SCContentFilter(desktopIndependentWindow: window)
            captureFrame = window.frame
        }
        pixelsPerPoint = request.retina ? Double(filter.pointPixelScale) : 1
        let width = Self.even(Double(captureFrame.width) * pixelsPerPoint)
        let height = Self.even(Double(captureFrame.height) * pixelsPerPoint)
        guard width >= 64, height >= 64 else {
            throw RecorderError.setup("The selected area is too small (\(width)×\(height)).")
        }
        videoSize = CGSize(width: width, height: height)
        if let free = Self.freeBytes(at: request.folder), free < 3_000_000_000 {
            throw RecorderError.setup("Your disk has only \(free / 1_000_000) MB free. Free up at least 3 GB, then record again.")
        }

        // 2. Capture settings: 60 fps, real cursor hidden, optional Mac audio
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        config.showsCursor = false
        // YUV 4:2:0 — the format the video encoder works in. 2.7× less data per frame than BGRA and no
        // colour conversion before encoding: the biggest saving for long, smooth recordings.
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 6
        config.capturesAudio = request.recordSystemAudio
        if request.recordSystemAudio {
            config.sampleRate = 48_000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
        }

        // 3. File writers + microphone + camera
        ErrorLog.shared.note("Creating raw.mov writer \(width)×\(height)")
        var setupError: Error?
        if let problem = ObjCExceptionCatcher.catching({
            do { try self.setUpWriter(width: width, height: height) } catch { setupError = error }
        }) { throw RecorderError.setup("file writer: \(problem)") }
        if let setupError { throw setupError }
        if let mic = request.microphone {
            ErrorLog.shared.note("Opening microphone: \(mic.localizedName)")
            var micError: Error?
            if let problem = ObjCExceptionCatcher.catching({
                do { try self.setUpMicrophone(mic) } catch { micError = error }
            }) { throw RecorderError.setup("microphone: \(problem)") }
            if let micError { throw micError }
        }
        if request.recordCamera {
            ErrorLog.shared.note("Connecting camera to camera.mov")
            let camWriter = CameraWriter(url: request.folder.appendingPathComponent(ProjectStore.cameraVideoName),
                                         timeline: timeline)
            cameraWriter = camWriter
            CameraManager.shared.setSink { buffer, hostPTS in
                camWriter.append(buffer, hostPTS: hostPTS)
            }
        }

        // 4. Start capturing
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if request.recordSystemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        self.stream = stream
        ErrorLog.shared.note("Starting ScreenCaptureKit stream")
        do {
            try await withTimeout(seconds: 15, what: "Starting screen capture") {
                try await stream.startCapture()
            }
        } catch {
            CameraManager.shared.setSink(nil)
            throw error
        }
        if let session = micSession, let problem = ObjCExceptionCatcher.catching({ session.startRunning() }) {
            throw RecorderError.setup("microphone start: \(problem)")
        }
        startTimers()
    }

    private static func even(_ value: Double) -> Int {
        let v = Int(value.rounded())
        return v - (v % 2)
    }

    private func setUpWriter(width: Int, height: Int) throws {
        let url = request.folder.appendingPathComponent(ProjectStore.rawVideoName)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        } catch {
            throw RecorderError.setup("Could not create raw.mov: \(error.localizedDescription)")
        }
        // Save the file in pieces every 5 s, so a crash does not lose the whole recording.
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)

        // HEVC handles very large Retina screens (H.264 cannot go above ~4K).
        // Screen content compresses very well: ~0.03 bits per pixel keeps text sharp while a 1–2 hour
        // recording stays a manageable size (about 5–16 GB per hour instead of 15–60 GB before).
        let pixelsPerSecond = Double(width * height) * Double(fps)
        let bitrate = Int(min(max(pixelsPerSecond * 0.03, 5_000_000), 36_000_000))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: Int(fps),
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw RecorderError.setup("The video settings were not accepted.") }
        writer.add(videoInput)
        // Our own pool of frame buffers: every screen picture is copied into one of these, because
        // ScreenCaptureKit re-uses its buffers (keeping them caused torn / out-of-order "glitch" frames).
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])

        func makeAudioInput(channels: Int, bitrate: Int) throws -> AVAssetWriterInput {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: bitrate,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecorderError.setup("The audio settings were not accepted.") }
            writer.add(input)
            return input
        }
        // Track order in the file: mic first, then Mac audio.
        if request.microphone != nil { micInput = try makeAudioInput(channels: 1, bitrate: 128_000) }
        if request.recordSystemAudio { systemInput = try makeAudioInput(channels: 2, bitrate: 192_000) }

        guard writer.startWriting() else {
            throw RecorderError.setup(writer.error?.localizedDescription ?? "The file writer did not start.")
        }
        self.writer = writer
        self.videoInput = videoInput
        self.adaptor = adaptor
        var session: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr {
            transfer = session
        } else {
            ErrorLog.shared.note("GPU frame copy not available; using the processor")
        }
    }

    private func setUpMicrophone(_ device: AVCaptureDevice) throws {
        let session = AVCaptureSession()
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecorderError.setup("Could not open the microphone \"\(device.localizedName)\": \(error.localizedDescription)")
        }
        guard session.canAddInput(input) else { throw RecorderError.setup("The microphone could not be used.") }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        // Deliver plain 48 kHz mono audio; the writer turns it into AAC.
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw RecorderError.setup("The microphone output could not be used.") }
        session.addOutput(output)
        micSession = session
    }

    private func startTimers() {
        queue.async { [weak self] in self?.startTimersOnQueue() }
    }

    /// Runs on `queue`. (A plain method, so the timer closures can capture `self` weakly without warnings.)
    private func startTimersOnQueue() {
        lastMicDate = Date()
        lastResumeDate = Date()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tick() }
        tickTimer = timer
        timer.resume()

        let watchdog = Watchdog(timeout: Self.stallTimeout, queue: queue)
        watchdog.start(progress: { [weak self] in
            guard let self else { return 0 }
            // While paused nothing is written on purpose, so report "still alive".
            if self.timeline.isPaused { return Int64(Date().timeIntervalSince1970) }
            return Int64(self.stats.framesWritten)
        }, onStall: { [weak self] seconds in
            self?.fail(RecorderError.stalled(Int(seconds)))
        })
        self.watchdog = watchdog
    }

    // MARK: - Pause / resume

    func pause() {
        timeline.pause(atHost: MouseEventLogger.hostNow())
    }

    func resume() {
        timeline.resume(atHost: MouseEventLogger.hostNow())
        queue.async {
            self.lastResumeDate = Date()
            self.lastMicDate = Date()
        }
        cameraWriter?.resetStallClock()
    }

    // MARK: - Incoming samples (on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopping, !failed, sampleBuffer.isValid else { return }
        if type == .screen {
            // Only "complete" frames carry a new picture. Others are idle/blank notices.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete,
                  let pixelBuffer = sampleBuffer.imageBuffer,
                  let out = timeline.outputTime(forHost: sampleBuffer.presentationTimeStamp)
            else { return }
            guard let copy = copyFrame(pixelBuffer) else {
                stats.framesDropped += 1
                return
            }
            appendVideo(copy, at: out, repeated: false)
        } else if type == .audio, let systemInput {
            if appendAudio(sampleBuffer, hostPTS: sampleBuffer.presentationTimeStamp, to: systemInput) {
                stats.systemAudioBuffers += 1
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        ErrorLog.shared.note("Screen capture stopped by macOS (\(userStopped ? "you clicked Stop in the menu bar" : error.localizedDescription))")
        queue.async {
            if userStopped {
                let callback = self.onUserStopped
                DispatchQueue.main.async { callback?() }
            } else {
                self.fail(RecorderError.streamStopped(error.localizedDescription))
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopping, !failed, let micInput else { return }
        lastMicDate = Date()
        let level = Self.peakLevel(sampleBuffer)
        stats.micPeak = max(stats.micPeak, level)
        stats.micRecentPeak = max(stats.micRecentPeak, level)
        let hostPTS = SampleTiming.toHost(sampleBuffer.presentationTimeStamp, from: micSession?.synchronizationClock)
        if appendAudio(sampleBuffer, hostPTS: hostPTS, to: micInput) {
            stats.micBuffers += 1
        }
    }

    /// Loudest 16-bit sample in a chunk (cheap: looks at every 8th sample).
    static func peakLevel(_ buffer: CMSampleBuffer) -> Int {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return 0 }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length,
                                          totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer, length >= 2 else { return 0 }
        let count = length / 2
        var peak: Int32 = 0
        pointer.withMemoryRebound(to: Int16.self, capacity: count) { samples in
            var i = 0
            while i < count { peak = max(peak, abs(Int32(samples[i]))); i += 8 }
        }
        return Int(peak)
    }

    /// Moves an audio buffer onto the output timeline and writes it. Returns true if written.
    private func appendAudio(_ buffer: CMSampleBuffer, hostPTS: CMTime, to input: AVAssetWriterInput) -> Bool {
        guard sessionStarted, let writer, writer.status == .writing else {
            if let writer, writer.status == .failed {
                fail(RecorderError.writerFailed(writer.error?.localizedDescription ?? "unknown error"))
            }
            return false
        }
        guard let rawOut = timeline.outputTime(forHost: hostPTS), rawOut >= firstPTS else { return false }
        // Never let audio overlap the previous chunk (this can happen right after a pause).
        // Audio chunks can arrive a hair early (clock jitter). Nudge them to follow the previous chunk
        // instead of throwing them away — throwing them away made audio go missing.
        var out = rawOut
        let key = ObjectIdentifier(input)
        if let lastEnd = audioEnds[key], out < lastEnd {
            if (lastEnd - out).seconds < 0.25 { out = lastEnd } else { return false }
        }
        guard input.isReadyForMoreMediaData else {
            if input === micInput { stats.micDropped += 1 }
            return false
        }
        guard let shifted = SampleTiming.shifted(buffer, by: CMTimeSubtract(out, buffer.presentationTimeStamp))
        else { return false }
        var appended = false
        if let problem = ObjCExceptionCatcher.catching({ appended = input.append(shifted) }) {
            fail(RecorderError.writerFailed("audio: \(problem)"))
            return false
        }
        if appended {
            let duration = CMSampleBufferGetDuration(shifted)
            audioEnds[key] = duration.isValid ? CMTimeAdd(out, duration) : out
        }
        return appended
    }

    /// Copies a ScreenCaptureKit frame into a buffer that belongs to us (from the writer's pool), because
    /// ScreenCaptureKit re-uses its buffers. The copy runs on the GPU (VideoToolbox pixel transfer); the old
    /// processor copy moved ~1.8 GB per second on a Retina screen and made the whole Mac lag.
    private func copyFrame(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pool = adaptor?.pixelBufferPool else { return nil }
        var made: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let dest = made else { return nil }
        if let transfer, VTPixelTransferSessionTransferImage(transfer, from: source, to: dest) == noErr {
            CVBufferPropagateAttachments(source, dest)
            return dest
        }
        return Self.cpuCopy(source, into: dest) ? dest : nil
    }

    /// Fallback: plane-by-plane copy on the processor (only if the GPU copy is unavailable).
    private static func cpuCopy(_ source: CVPixelBuffer, into dest: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(source) == CVPixelBufferGetPixelFormatType(dest) else { return false }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(dest, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dest, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        let planes = max(CVPixelBufferGetPlaneCount(source), 1)
        let planar = CVPixelBufferIsPlanar(source)
        for plane in 0..<planes {
            let src = planar ? CVPixelBufferGetBaseAddressOfPlane(source, plane) : CVPixelBufferGetBaseAddress(source)
            let dst = planar ? CVPixelBufferGetBaseAddressOfPlane(dest, plane) : CVPixelBufferGetBaseAddress(dest)
            guard let src, let dst else { return false }
            let srcRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(source, plane) : CVPixelBufferGetBytesPerRow(source)
            let dstRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(dest, plane) : CVPixelBufferGetBytesPerRow(dest)
            let rows = planar ? min(CVPixelBufferGetHeightOfPlane(source, plane), CVPixelBufferGetHeightOfPlane(dest, plane))
                              : min(CVPixelBufferGetHeight(source), CVPixelBufferGetHeight(dest))
            let bytes = min(srcRow, dstRow)
            if srcRow == dstRow {
                memcpy(dst, src, srcRow * rows)
            } else {
                for r in 0..<rows { memcpy(dst + r * dstRow, src + r * srcRow, bytes) }
            }
        }
        return true
    }

    private func appendVideo(_ pixelBuffer: CVPixelBuffer, at out: CMTime, repeated: Bool) {
        guard let writer, let videoInput, let adaptor else { return }
        if writer.status == .failed {
            fail(RecorderError.writerFailed(writer.error?.localizedDescription ?? "unknown error"))
            return
        }
        guard writer.status == .writing else { return }
        if !sessionStarted {
            ErrorLog.shared.note("First video frame received")
            if let problem = ObjCExceptionCatcher.catching({ writer.startSession(atSourceTime: out) }) {
                fail(RecorderError.writerFailed("start: \(problem)"))
                return
            }
            firstPTS = out
            sessionStarted = true
        }
        if lastPTS.isValid && out <= lastPTS { return }
        guard videoInput.isReadyForMoreMediaData else {
            stats.framesDropped += 1
            return
        }
        var appended = false
        if let problem = ObjCExceptionCatcher.catching({ appended = adaptor.append(pixelBuffer, withPresentationTime: out) }) {
            fail(RecorderError.writerFailed("video: \(problem)"))
            return
        }
        if appended {
            lastPTS = out
            lastPixelBuffer = pixelBuffer
            stats.framesWritten += 1
            if repeated { stats.framesRepeated += 1 }
        } else {
            fail(RecorderError.writerFailed(writer.error?.localizedDescription ?? "a frame could not be added"))
        }
    }

    /// Runs 10× a second.
    private func tick() {
        guard !stopping, !failed else { return }
        let paused = timeline.isPaused

        // ScreenCaptureKit sends no frames while the screen is still, so repeat the last picture.
        if !paused, sessionStarted, let pixelBuffer = lastPixelBuffer {
            let nowHost = CMTime(seconds: MouseEventLogger.hostNow(), preferredTimescale: 1_000_000_000)
            // Stamp the copy a little in the past: a real frame can arrive up to ~0.15 s after it was
            // captured, and stamping "now" made that real frame look late, so it was thrown away (a jump).
            if let nowOut = timeline.outputTime(forHost: nowHost) {
                let stamp = CMTimeSubtract(nowOut, CMTime(value: 15, timescale: 100))
                if (stamp - lastPTS).seconds > 0.25 {
                    appendVideo(pixelBuffer, at: stamp, repeated: true)
                }
            }
        }

        tickCount += 1
        guard tickCount % 10 == 0 else { return }

        // Every 10 s: is there still room on the disk? Long recordings must never fill it up completely.
        if tickCount % 100 == 0, !diskFullHandled, let free = Self.freeBytes(at: request.folder), free < 1_500_000_000 {
            diskFullHandled = true
            let message = "Your disk was almost full (\(free / 1_000_000) MB left), so Capro stopped and saved the recording."
            warnings.append(message)
            ErrorLog.shared.log(message, projectFolder: request.folder)
            let callback = onDiskFull
            DispatchQueue.main.async { callback?() }
        }

        // Once a second: health checks for camera and microphone.
        if !paused {
            let sinceResume = Date().timeIntervalSince(lastResumeDate)
            // A camera or microphone problem must NOT end the screen recording: switch that part off,
            // keep recording the screen, and report it when you stop.
            if let cameraWriter, !cameraGaveUp {
                let health = cameraWriter.health()
                stats.cameraFrames = health.frames
                if let failure = health.failure {
                    giveUpOnCamera("The camera stopped working: \(failure.localizedDescription)")
                } else if min(health.secondsSinceLastFrame, sinceResume) >= Self.stallTimeout {
                    giveUpOnCamera("The camera stopped sending pictures for 30 seconds (unplugged, or used by another app?).")
                }
            }
            if micInput != nil, !micGaveUp, min(Date().timeIntervalSince(lastMicDate), sinceResume) >= Self.stallTimeout {
                micGaveUp = true
                warnings.append("The microphone stopped sending sound for 30 seconds (unplugged?). The rest of the recording has no voice.")
                ErrorLog.shared.log(warnings.last!, projectFolder: request.folder)
            }
        }

        if micGaveUp { stats.micRecentPeak = -1 }       // -1 = the mic stopped
        let snapshot = stats
        stats.micRecentPeak = 0
        let callback = onStats
        DispatchQueue.main.async { callback?(snapshot) }
    }

    static func freeBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private func giveUpOnCamera(_ message: String) {
        cameraGaveUp = true
        CameraManager.shared.setSink(nil)
        warnings.append(message + " The screen kept recording.")
        ErrorLog.shared.log(message, projectFolder: request.folder)
    }

    private func fail(_ error: Error) {
        guard !failed, !stopping else { return }
        failed = true
        let callback = onFatalError
        DispatchQueue.main.async { callback?(error) }
    }

    // MARK: - Stop

    /// Stops everything and finishes raw.mov (and camera.mov). Each file gets at most `finishTimeout` to close.
    func stop() async -> Result<RecordingResult, Error> {
        // Make sure a paused recording is "closed" so the timeline is complete.
        if timeline.isPaused { timeline.resume(atHost: MouseEventLogger.hostNow()) }
        queue.sync { self.stopping = true }
        CameraManager.shared.setSink(nil)

        if let stream {
            do {
                try await withTimeout(seconds: 10, what: "Stopping screen capture") {
                    try await stream.stopCapture()
                }
            } catch {
                // The stream may already be stopped (for example after an error). Keep going and save the file.
                ErrorLog.shared.log("While stopping capture: \(error.localizedDescription)", projectFolder: request.folder)
            }
        }
        micSession?.stopRunning()

        // Finish camera.mov alongside raw.mov
        var cameraResult: Result<CameraWriter.Result, Error>?
        if let cameraWriter {
            cameraResult = await cameraWriter.finish()
        }

        let screenResult: Result<RecordingResult, Error> = await withCheckedContinuation { (continuation: CheckedContinuation<Result<RecordingResult, Error>, Never>) in
            queue.async {
                self.tickTimer?.cancel()
                self.tickTimer = nil
                self.watchdog?.stop()

                guard let writer = self.writer else {
                    continuation.resume(returning: .failure(RecorderError.setup("The file writer was never created.")))
                    return
                }
                guard self.sessionStarted, writer.status == .writing else {
                    let error: Error = writer.status == .failed
                        ? RecorderError.writerFailed(writer.error?.localizedDescription ?? "unknown error")
                        : RecorderError.noFrames
                    writer.cancelWriting()
                    continuation.resume(returning: .failure(error))
                    return
                }

                // Hold the last picture until the moment Stop was pressed.
                if let pixelBuffer = self.lastPixelBuffer,
                   let nowOut = self.timeline.outputTime(forHost: CMTime(seconds: MouseEventLogger.hostNow(), preferredTimescale: 1_000_000_000)) {
                    self.appendVideo(pixelBuffer, at: nowOut, repeated: true)
                }

                // Only tracks that really got sound end up in raw.mov. Listing an empty one shifted the names
                // (Mac sound was then treated as the microphone in the editor).
                var tracks: [String] = []
                if self.micInput != nil && self.stats.micBuffers > 0 { tracks.append("mic") }
                if self.systemInput != nil && self.stats.systemAudioBuffers > 0 { tracks.append("system") }

                let result = RecordingResult(
                    videoStartOutput: self.firstPTS.seconds,
                    durationSeconds: (self.lastPTS - self.firstPTS).seconds,
                    stats: self.stats,
                    videoSize: self.videoSize,
                    captureFrame: self.captureFrame,
                    pixelsPerPoint: self.pixelsPerPoint,
                    hasMic: self.micInput != nil && self.stats.micBuffers > 0,
                    hasSystemAudio: self.systemInput != nil && self.stats.systemAudioBuffers > 0,
                    audioTracks: tracks,
                    camera: nil,
                    warnings: self.warnings)

                let once = OnceFlag()
                if let problem = ObjCExceptionCatcher.catching({
                    self.videoInput?.markAsFinished()
                    self.micInput?.markAsFinished()
                    self.systemInput?.markAsFinished()
                }) {
                    ErrorLog.shared.log("While finishing inputs: \(problem)", projectFolder: self.request.folder)
                }
                let box = UncheckedBox(writer)
                writer.finishWriting {
                    guard once.claim() else { return }
                    let writer = box.value
                    if writer.status == .completed {
                        continuation.resume(returning: .success(result))
                    } else {
                        continuation.resume(returning: .failure(
                            RecorderError.writerFailed(writer.error?.localizedDescription ?? "the file could not be finished")))
                    }
                }
                // Long recordings (1–2 h) on a busy or slow disk can take a while to close.
                self.queue.asyncAfter(deadline: .now() + Self.finishTimeout) {
                    guard once.claim() else { return }
                    // Do not cancel: cancelling may delete the file. Thanks to the 5-second
                    // fragments, most of the recording can usually still be opened.
                    continuation.resume(returning: .failure(RecorderError.finishTimedOut))
                }
            }
        }

        switch screenResult {
        case .success(var result):
            result.camera = cameraResult
            return .success(result)
        case .failure(let error):
            return .failure(error)
        }
    }
}

/// Carries a non-Sendable object into a completion handler that we know runs safely.
final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
