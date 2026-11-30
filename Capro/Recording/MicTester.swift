@preconcurrency import AVFoundation
import Foundation

/// "Test" button next to the microphone: listens for 5 seconds and shows a live level meter,
/// so you can see the mic works before you record. Stops by itself.
@MainActor
final class MicTester: ObservableObject {
    @Published private(set) var level: Double = 0        // 0…1
    @Published private(set) var isRunning = false
    @Published private(set) var heardSomething = false

    private var session: AVCaptureSession?
    private let listener = MicLevelListener()
    private var stopTask: Task<Void, Never>?

    func start(device: AVCaptureDevice?) {
        stop()
        guard let device = device ?? AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let problem = ObjCExceptionCatcher.catching {
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(output) { session.addOutput(output) }
        }
        guard problem == nil else { return }
        listener.onLevel = { [weak self] value in
            Task { @MainActor in
                guard let self else { return }
                // fall slowly, rise fast — like a real meter
                self.level = max(value, self.level * 0.8)
                if value > 0.01 { self.heardSomething = true }
            }
        }
        output.setSampleBufferDelegate(listener, queue: listener.queue)
        self.session = session
        heardSomething = false
        isRunning = true
        listener.queue.async { session.startRunning() }
        stopTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self.stop()
        }
    }

    func stop() {
        stopTask?.cancel()
        if let session { listener.queue.async { session.stopRunning() } }
        session = nil
        isRunning = false
        level = 0
    }
}

final class MicLevelListener: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "Capro.mictest")
    var onLevel: ((Double) -> Void)?
    private var lastSent = Date.distantPast
    private var peak = 0

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        peak = max(peak, RecordingSession.peakLevel(sampleBuffer))
        // update the meter ~12× a second (not for every audio chunk)
        if Date().timeIntervalSince(lastSent) > 0.08 {
            let value = min(1, Double(peak) / 12_000)
            peak = 0
            lastSent = Date()
            onLevel?(value)
        }
    }
}
