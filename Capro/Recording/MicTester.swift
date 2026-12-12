@preconcurrency import AVFoundation
import Foundation

/// "Test" button next to the microphone: listens for 5 seconds and shows a live level meter,
/// so you can see the mic works before you record. Stops by itself.
@MainActor
final class MicTester: ObservableObject {
    enum Result: Equatable {
        case heard(String)             // mic name
        case silent(String)            // sound arrived, but only silence
        case nothing(String)           // no sound arrived at all
        case failed(String)            // message
    }

    @Published private(set) var level: Double = 0        // 0…1
    @Published private(set) var isRunning = false
    @Published private(set) var heardSomething = false
    @Published private(set) var testedName = ""
    /// What the last test found (stays on screen until you test again or pick another mic).
    @Published private(set) var result: Result?

    private var session: AVCaptureSession?
    private let listener = MicLevelListener()
    private var stopTask: Task<Void, Never>?

    func start(device: AVCaptureDevice?) {
        stop()
        result = nil
        guard let device = device ?? AVCaptureDevice.default(for: .audio) else {
            result = .failed("No microphone was found. Plug one in, or check System Settings → Sound → Input.")
            return
        }
        testedName = device.localizedName
        // Without permission macOS gives Capro silence, which looks like a broken mic.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task { @MainActor in
                    if await AVCaptureDevice.requestAccess(for: .audio) { self.start(device: device) }
                    else { self.result = .failed(Permissions.microphoneHelp) }
                }
            } else {
                result = .failed(Permissions.microphoneHelp)
            }
            return
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            result = .failed("\(device.localizedName) could not be opened: \(error.localizedDescription)")
            return
        }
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
        var added = false
        let problem = ObjCExceptionCatcher.catching {
            guard session.canAddInput(input), session.canAddOutput(output) else { return }
            session.addInput(input)
            session.addOutput(output)
            added = true
        }
        guard problem == nil, added else {
            result = .failed("\(device.localizedName) could not be used (another app may be using it).")
            return
        }
        listener.reset()
        listener.onLevel = { [weak self] value in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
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
            self.finish()
        }
    }

    /// The 5 seconds are over: say what we found.
    private func finish() {
        let name = testedName
        let chunks = listener.chunkCount
        let heard = heardSomething
        stop()
        if heard {
            result = .heard(name)
        } else if chunks == 0 {
            result = .nothing(name)
        } else {
            result = .silent(name)
        }
        ErrorLog.shared.note("Mic test \(name): \(heard ? "heard sound" : (chunks == 0 ? "no sound arrived" : "only silence"))")
    }

    func stop() {
        stopTask?.cancel()
        if let session { listener.queue.async { session.stopRunning() } }
        session = nil
        isRunning = false
        level = 0
    }

    /// You picked another microphone: the old result no longer applies.
    func clearResult() { result = nil }
}

final class MicLevelListener: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "Capro.mictest")
    var onLevel: ((Double) -> Void)?
    private var lastSent = Date.distantPast
    private var peak = 0
    private let countLock = NSLock()
    private var chunks = 0
    /// How many sound chunks arrived since `reset()` (0 = the mic sent nothing at all).
    var chunkCount: Int { countLock.lock(); defer { countLock.unlock() }; return chunks }

    func reset() { countLock.lock(); chunks = 0; countLock.unlock() }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        countLock.lock(); chunks += 1; countLock.unlock()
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
