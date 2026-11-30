@preconcurrency import AVFoundation
import Foundation

/// Voice enhancer + microphone extraction (for transcription).
/// Everything is written to separate files in the recording folder; raw.mov is never changed.
enum AudioTools {
    static let enhancedName = "mic-enhanced.caf"
    static let micCopyName = "mic-original.caf"

    enum Mode { case copy, enhance }

    /// Reads one audio track of raw.mov (mono) and writes it to `outURL`, either as-is or enhanced.
    /// The output starts at raw.mov time 0 (silence is added before the first sample), so it lines up exactly.
    /// `progress` gets 0…1. Throws if something fails or the task is cancelled. Stops if stuck for 30 s.
    static func process(rawURL: URL, trackIndex: Int, mode: Mode, outURL: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: rawURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard trackIndex < tracks.count else { throw RecorderError.setup("This recording has no microphone track.") }
        let track = tracks[trackIndex]
        let duration = max(try await asset.load(.duration).seconds, 0.1)

        try await Task.detached(priority: .userInitiated) {
            // Pass 1 (enhance only): how loud is the voice? (90th percentile of 50 ms loudness blocks)
            var gain: Float = 1
            if mode == .enhance {
                var blocks: [Float] = []
                var acc: Float = 0, n = 0, blockSize = 2400
                try read(asset: asset, track: track, duration: duration, progress: { progress($0 * 0.3) }) { samples, rate in
                    blockSize = Int(rate * 0.05)
                    for x in samples {
                        acc += x * x; n += 1
                        if n >= blockSize { blocks.append((acc / Float(n)).squareRoot()); acc = 0; n = 0 }
                    }
                }
                let loud = blocks.filter { $0 > 0.0005 }.sorted()
                if !loud.isEmpty {
                    let speech = loud[min(loud.count - 1, Int(Double(loud.count) * 0.9))]
                    gain = min(max(0.1 / max(speech, 0.0001), 0.5), 10)     // voice ≈ -20 dBFS
                }
            }

            // Pass 2: process + write
            try? FileManager.default.removeItem(at: outURL)
            var file: AVAudioFile?
            var chain: VoiceChain?
            try read(asset: asset, track: track, duration: duration,
                     progress: { progress(mode == .enhance ? 0.3 + $0 * 0.7 : $0) }) { samples, rate in
                if file == nil {
                    let settings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true,
                    ]
                    file = try AVAudioFile(forWriting: outURL, settings: settings,
                                           commonFormat: .pcmFormatFloat32, interleaved: false)
                    chain = VoiceChain(rate: Float(rate), gain: gain)
                }
                guard let file else { return }
                var out = samples
                if mode == .enhance, chain != nil {
                    for i in out.indices { out[i] = chain!.process(out[i]) }
                }
                try write(out, to: file)
            } leadingSilence: { seconds, rate in
                // Called once with the time of the first sample: pad with silence so the file starts at 0.
                if file == nil {
                    let settings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true,
                    ]
                    file = try AVAudioFile(forWriting: outURL, settings: settings,
                                           commonFormat: .pcmFormatFloat32, interleaved: false)
                    chain = VoiceChain(rate: Float(rate), gain: gain)
                }
                if let file, seconds > 0.0005 {
                    try write([Float](repeating: 0, count: Int(seconds * rate)), to: file)
                }
            }
            guard file != nil else { throw RecorderError.setup("The microphone track is empty.") }
            progress(1)
        }.value
    }

    /// Reads the track as mono floats, chunk by chunk.
    private static func read(asset: AVAsset, track: AVAssetTrack, duration: Double,
                             progress: (Double) -> Void,
                             chunk: ([Float], Double) throws -> Void,
                             leadingSilence: ((Double, Double) throws -> Void)? = nil) throws {
        let reader = try AVAssetReader(asset: asset)
        // No sample-rate / channel keys: Apple's reader rejects some conversions. We keep the track's own rate.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        var startProblem: String?
        let problem = ObjCExceptionCatcher.catching {
            guard reader.canAdd(output) else { startProblem = "the audio could not be read"; return }
            reader.add(output)
            if !reader.startReading() { startProblem = reader.error?.localizedDescription ?? "the audio could not be read" }
        }
        if let problem { throw RecorderError.setup("Audio: \(problem)") }
        if let startProblem { throw RecorderError.setup("Audio: \(startProblem)") }

        var first = true
        var lastData = Date()
        while true {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            var sample: CMSampleBuffer?
            if let p = ObjCExceptionCatcher.catching({ sample = output.copyNextSampleBuffer() }) {
                throw RecorderError.setup("Audio: \(p)")
            }
            guard let sample else { break }
            guard let format = sample.formatDescription,
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(sample) else {
                if Date().timeIntervalSince(lastData) > 30 { throw RecorderError.setup("Audio reading got stuck for 30 seconds.") }
                continue
            }
            lastData = Date()
            let rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000
            let channels = max(Int(asbd.mChannelsPerFrame), 1)
            if first {
                first = false
                try leadingSilence?(max(0, sample.presentationTimeStamp.seconds), rate)
            }
            let length = CMBlockBufferGetDataLength(block)
            var interleaved = [Float](repeating: 0, count: length / 4)
            let status = interleaved.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            let mono: [Float]
            if channels == 1 {
                mono = interleaved
            } else {
                mono = stride(from: 0, to: interleaved.count - channels + 1, by: channels).map { interleaved[$0] }
            }
            try chunk(mono, rate)
            progress(min(1, sample.presentationTimeStamp.seconds / duration))
        }
        if reader.status == .failed {
            throw RecorderError.setup("Audio: \(reader.error?.localizedDescription ?? "reading failed")")
        }
    }

    private static func write(_ samples: [Float], to file: AVAudioFile) throws {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
    }
}

/// The voice chain: rumble filter → gentle noise reduction between words → level → compressor
/// → presence (clarity) → soft limiter. Tuned to sound natural, not "processed".
private struct VoiceChain {
    var highPass: Biquad
    var presence: Biquad
    var air: Biquad
    let gain: Float
    // gate
    var env: Float = 0
    var gateGain: Float = 1
    let envRelease: Float
    // compressor
    var power: Float = 0
    var compGain: Float = 1
    let powerCoef: Float
    let attack: Float
    let release: Float

    init(rate: Float, gain: Float) {
        highPass = .highPass(freq: 85, q: 0.707, rate: rate)
        presence = .peaking(freq: 3200, q: 0.9, gainDB: 3, rate: rate)
        air = .peaking(freq: 9000, q: 0.7, gainDB: 1.5, rate: rate)
        self.gain = gain
        envRelease = exp(-1 / (0.12 * rate))
        powerCoef = exp(-1 / (0.012 * rate))
        attack = 1 - exp(-1 / (0.005 * rate))
        release = 1 - exp(-1 / (0.15 * rate))
    }

    mutating func process(_ input: Float) -> Float {
        var x = highPass.process(input) * gain
        // Noise reduction between words: quiet parts are turned down by up to 12 dB, smoothly.
        let a = abs(x)
        env = max(a, env * envRelease)
        let gateTarget: Float = env < 0.006 ? 0.25 : 1
        gateGain += (gateTarget - gateGain) * (gateTarget > gateGain ? 0.01 : 0.0004)
        x *= gateGain
        // Compressor: above -22 dBFS, ratio 3:1
        power = powerCoef * power + (1 - powerCoef) * x * x
        let levelDB = 10 * log10(max(power, 1e-10))
        let over = levelDB + 22
        let targetGain: Float = over > 0 ? pow(10, -over * (1 - 1 / 3) / 20) : 1
        compGain += (targetGain - compGain) * (targetGain < compGain ? attack : release)
        x *= compGain * 1.6                      // make-up gain (≈ +4 dB)
        x = air.process(presence.process(x))
        // Soft limiter: never clips
        let m = abs(x)
        if m > 0.9 { x = (x < 0 ? -1 : 1) * (0.9 + 0.09 * tanh((m - 0.9) / 0.09)) }
        return x
    }
}

/// Standard "audio EQ cookbook" filter.
private struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var z1: Float = 0, z2: Float = 0

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    static func highPass(freq: Float, q: Float, rate: Float) -> Biquad {
        let w = 2 * Float.pi * freq / rate, alpha = sin(w) / (2 * q), c = cos(w)
        let a0 = 1 + alpha
        return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0,
                      a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    static func peaking(freq: Float, q: Float, gainDB: Float, rate: Float) -> Biquad {
        let A = pow(10, gainDB / 40), w = 2 * Float.pi * freq / rate, alpha = sin(w) / (2 * q), c = cos(w)
        let a0 = 1 + alpha / A
        return Biquad(b0: (1 + alpha * A) / a0, b1: -2 * c / a0, b2: (1 - alpha * A) / a0,
                      a1: -2 * c / a0, a2: (1 - alpha / A) / a0)
    }
}
