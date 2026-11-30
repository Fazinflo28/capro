import AppKit
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation

/// Runs the webcam. The same camera session feeds the live bubble on screen
/// and (while recording) the camera.mov writer.
final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = CameraManager()

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "Capro.camera.session")
    private let outputQueue = DispatchQueue(label: "Capro.camera.output", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private var currentInput: AVCaptureDeviceInput?

    private let sinkLock = NSLock()
    private var sink: ((CMSampleBuffer, CMTime) -> Void)?

    private(set) var currentDeviceName: String = ""

    /// Live camera picture for the preview inside the Capro window.
    let previewLayer: AVSampleBufferDisplayLayer = {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspectFill
        layer.backgroundColor = NSColor.black.cgColor
        return layer
    }()

    /// Live camera picture for the floating bubble. Fed with the same frames as `previewLayer`.
    /// (The bubble used to attach its own AVCaptureVideoPreviewLayer to the running camera from the main
    /// thread and change its mirroring on every resize — that changed Apple's camera graph while it was
    /// delivering frames and crashed inside CoreMediaIO. Now nothing touches the live camera but `sessionQueue`.)
    let bubbleLayer: AVSampleBufferDisplayLayer = {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspectFill
        layer.backgroundColor = NSColor.black.cgColor
        return layer
    }()

    /// Set by the bubble while it is on screen.
    var feedsBubble = false

    /// All cameras: built-in, USB / webcam-mode cameras (e.g. DJI Osmo Action), and iPhone (Continuity Camera).
    static func availableCameras() -> [AVCaptureDevice] {
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                                       mediaType: .video,
                                                       position: .unspecified).devices
        // Hide Capro-irrelevant virtual cameras that show nothing (some apps install these)
        return devices.filter { !$0.localizedName.localizedCaseInsensitiveContains("Desk View") }
    }

    enum Kind { case builtIn, iPhone, usb }

    static func kind(of device: AVCaptureDevice) -> Kind {
        if device.deviceType == .continuityCamera { return .iPhone }
        if device.deviceType == .external { return .usb }
        return .builtIn
    }

    /// SF Symbol for the camera list.
    static func icon(for device: AVCaptureDevice) -> String {
        switch kind(of: device) {
        case .iPhone: return "iphone"
        case .usb: return "camera"
        case .builtIn: return "laptopcomputer"
        }
    }

    static func subtitle(for device: AVCaptureDevice) -> String {
        switch kind(of: device) {
        case .iPhone: return "iPhone (Continuity Camera)"
        case .usb: return "USB camera"
        case .builtIn: return "Built-in"
        }
    }

    /// Starts (or switches) the camera. Runs off the main thread; has a 10 s limit.
    func start(device: AVCaptureDevice) async throws {
        try await withTimeout(seconds: 10, what: "Starting the camera") {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.sessionQueue.async {
                    do {
                        // Already running with this camera: change nothing. Re-configuring a LIVE camera
                        // (format / frame rate) crashed inside Apple's camera system (CoreMediaIO).
                        if self.session.isRunning, self.currentInput?.device.uniqueID == device.uniqueID {
                            continuation.resume()
                            return
                        }
                        if self.session.isRunning { self.session.stopRunning() }
                        try self.configure(device: device)
                        // The custom light mode is only for USB / external cameras (e.g. DJI), and only
                        // while the camera is stopped. The built-in camera uses the simple 720p preset.
                        if Self.usesLightMode(device) { self.applyLightMode(to: device) }
                        self.session.startRunning()
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if currentInput?.device.uniqueID != device.uniqueID {
            if let currentInput { session.removeInput(currentInput) }
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw RecorderError.setup("The camera \"\(device.localizedName)\" could not be used (another app may be using it).")
            }
            session.addInput(input)
            currentInput = input
            currentDeviceName = device.localizedName
        }

        // Light camera mode (720p–1080p, 30 fps) is applied right after this, in applyLightMode(to:).
        // Preset only as a starting point / fallback.
        if !Self.usesLightMode(device) {
            if session.canSetSessionPreset(.hd1280x720) {
                session.sessionPreset = .hd1280x720        // plenty for the bubble, much lighter than 1080p
            } else if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
        }

        if !session.outputs.contains(output) {
            // The camera's own (YUV) format: no costly conversion of every frame; the encoder takes it directly.
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: outputQueue)
            guard session.canAddOutput(output) else { throw RecorderError.setup("The camera output could not be added.") }
            session.addOutput(output)
        }
    }

    /// Picks a light camera mode: about 720p–1080p at 30 fps. USB / action cameras (e.g. DJI) often do not offer
    /// the 720p preset and then ran in 4K — far too heavy to decode + record live (lag). On the Mac, setting
    /// the device's format directly (after it is in the session) is how you choose the mode.
    private func applyLightMode(to device: AVCaptureDevice) {
        guard let format = Self.bestFormat(for: device) else { return }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            if format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && 30 <= $0.maxFrameRate }) {
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            }
            device.unlockForConfiguration()
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            ErrorLog.shared.note("Camera mode: \(d.width)×\(d.height) @ 30 fps (\(device.localizedName))")
        } catch {
            ErrorLog.shared.note("Camera mode could not be set: \(error.localizedDescription)")
        }
    }

    /// External cameras (USB, DJI…) that need an explicit light mode. Built-in and iPhone cameras use the preset.
    static func usesLightMode(_ device: AVCaptureDevice) -> Bool {
        kind(of: device) == .usb && bestFormat(for: device) != nil
    }

    /// The lightest good-looking mode: closest to 1280×720 (never above 1920×1080) that can do 30 fps.
    static func bestFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width >= 960 && d.width <= 1920 && d.height <= 1080
                && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 24 }
        }
        func score(_ f: AVCaptureDevice.Format) -> Double {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let areaDiff = abs(Double(Int(d.width) * Int(d.height)) - 1280 * 720) / (1280 * 720)
            let does30 = f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && 30 <= $0.maxFrameRate }
            return areaDiff + (does30 ? 0 : 1)
        }
        return candidates.min { score($0) < score($1) }
    }

    /// While a sink is set, every camera frame is passed to it (with its host-clock time).
    func setSink(_ newSink: ((CMSampleBuffer, CMTime) -> Void)?) {
        sinkLock.lock(); sink = newSink; sinkLock.unlock()
    }

    /// Set to false while Capro is in the background (saves work).
    var feedsWindowPreview = true

    private var lastFrameHost: Double = 0   // guarded by sinkLock

    /// Waits until the camera delivers a fresh picture (true) or the time runs out (false).
    /// Read under the lock in a normal (non-async) function — Swift does not allow NSLock inside async code.
    private func lastFrameTime() -> Double {
        sinkLock.lock(); defer { sinkLock.unlock() }
        return lastFrameHost
    }

    func waitForFrame(seconds: Double) async -> Bool {
        let asked = MouseEventLogger.hostNow()
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let last = lastFrameTime()
            if last >= asked - 0.5 { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = MouseEventLogger.hostNow()
        sinkLock.lock(); lastFrameHost = now; sinkLock.unlock()
        if feedsWindowPreview { ScreenPreview.show(sampleBuffer, on: previewLayer) }
        if feedsBubble { ScreenPreview.show(sampleBuffer, on: bubbleLayer) }
        sinkLock.lock(); let sink = self.sink; sinkLock.unlock()
        guard let sink else { return }
        let hostPTS = SampleTiming.toHost(sampleBuffer.presentationTimeStamp, from: session.synchronizationClock)
        sink(sampleBuffer, hostPTS)
    }
}
