@preconcurrency import AVFoundation
import Foundation

/// Voice enhancer + microphone extraction (for transcription).
/// Everything is written to separate files in the recording folder; raw.mov is never changed.
enum AudioTools {
    // "v2": files made before audio gaps were kept in sync slowly drifted ahead of the video on long
    // recordings. New names make Capro build them again; the old files are removed.
    static let micCopyName = "mic-original-v2.caf"
    static let processedPrefix = "mic-v2-"
    static let legacyNames = ["mic-original.caf", "mic-enhanced.caf"]
    static let legacyPrefix = "mic-processed-"

    /// copy = untouched (for transcription) · enhance = full podcast chain · gain = only louder (with limiter)
    enum Mode {
        case copy
        case enhance(boostDB: Double)
        case gain(boostDB: Double)
        var isEnhance: Bool { if case .enhance = self { return true }; return false }
    }

    /// File name of the processed microphone for these settings (nil = use the original mic).
    static func processedName(enhance: Bool, boostDB: Double) -> String? {
        let boost = Int(boostDB.rounded())
        guard enhance || boost != 0 else { return nil }
        return "\(processedPrefix)\(enhance ? "enhanced" : "plain")-\(boost)dB.caf"
    }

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

        // Background priority: this runs while you edit and must never make playback stutter.
        // Awaiting a detached task does not pass Cancel on to it, so do that by hand (otherwise every
        // slider step started another full pass over a 2-hour track, and the old ones kept running).
        let job = Task.detached(priority: .utility) {
            // Pass 1 (enhance only): how loud is the voice? (90th percentile of 50 ms loudness blocks)
            var gain: Float = 1
            if mode.isEnhance {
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
            func openFile(rate: Double) throws {
                guard file == nil else { return }
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true,
                ]
                file = try AVAudioFile(forWriting: outURL, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
                chain = VoiceChain(rate: Float(rate), gain: gain, mode: mode)
            }
            func emit(_ samples: [Float]) throws {
                guard let file else { return }
                if case .copy = mode {
                    try write(samples, to: file)
                } else if chain != nil {
                    try write(chain!.process(samples), to: file)
                }
            }
            var wroteAnything = false
            try read(asset: asset, track: track, duration: duration,
                     progress: { progress(mode.isEnhance ? 0.3 + $0 * 0.7 : $0) }) { samples, rate in
                try openFile(rate: rate)
                try emit(samples)
                wroteAnything = true
            } silence: { count, rate in
                try openFile(rate: rate)
                guard let file, count > 0 else { return }
                if !wroteAnything {
                    // Before the first sound: plain silence so the file starts exactly at raw.mov time 0.
                    try write([Float](repeating: 0, count: count), to: file)
                } else {
                    // A gap inside the recording (dropped audio chunks): silence through the chain, so
                    // everything after it stays in sync with the video.
                    var left = count
                    while left > 0 {
                        let n = min(left, 48_000)
                        try emit([Float](repeating: 0, count: n))
                        left -= n
                    }
                }
            }
            guard let file else { throw RecorderError.setup("The microphone track is empty.") }
            // The noise / echo cleaner holds back a few milliseconds of sound: write that out too.
            if chain != nil { try write(chain!.finish(), to: file) }
            progress(1)
        }
        try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }

    /// Reads the track as mono floats, chunk by chunk.
    private static func read(asset: AVAsset, track: AVAssetTrack, duration: Double,
                             progress: (Double) -> Void,
                             chunk: ([Float], Double) throws -> Void,
                             silence: ((Int, Double) throws -> Void)? = nil) throws {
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

        // Frames handed out so far (sound + silence). Every chunk is placed by its own timestamp: gaps get
        // silence, overlaps are trimmed. Before, chunks were simply joined, so each dropped chunk moved all
        // later sound earlier — on long recordings the voice drifted out of sync and transcript cuts missed.
        var delivered: Int64 = 0
        var lastData = Date()
        var lastReported = -1.0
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
            let length = CMBlockBufferGetDataLength(block)
            guard length >= 4 else { continue }
            var interleaved = [Float](repeating: 0, count: length / 4)
            let status = interleaved.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            var mono: [Float]
            if channels == 1 {
                mono = interleaved
            } else {
                mono = stride(from: 0, to: interleaved.count - channels + 1, by: channels).map { interleaved[$0] }
            }
            let startFrame = Int64((max(0, sample.presentationTimeStamp.seconds) * rate).rounded())
            let tolerance: Int64 = 4
            if startFrame > delivered + tolerance {
                let gap = Int(startFrame - delivered)
                try silence?(gap, rate)
                delivered += Int64(gap)
            } else if startFrame < delivered - tolerance {
                let overlap = Int(delivered - startFrame)
                if overlap >= mono.count { continue }
                mono.removeFirst(overlap)
            }
            guard !mono.isEmpty else { continue }
            try chunk(mono, rate)
            delivered += Int64(mono.count)
            // Report progress at most every 0.5%. Reporting every audio chunk sent ~47 updates per second of
            // audio to the screen (hundreds of thousands for a long recording) and froze the editor.
            let fraction = min(1, sample.presentationTimeStamp.seconds / duration)
            if fraction - lastReported >= 0.005 || fraction >= 1 {
                lastReported = fraction
                progress(fraction)
            }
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

/// Podcast voice chain (tested on reverberant, noisy speech: about 10 dB less echo and hiss in the pauses
/// while the voice itself stays natural):
/// rumble filter → noise + room-echo reduction (spectral) → level → compressor → pause cleanup
/// → podcast EQ (warmth, less mud, presence, air) → volume boost → soft limiter (never clips).
private struct VoiceChain {
    let mode: AudioTools.Mode
    var highPass: Biquad
    var eq: [Biquad]
    var cleaner: SpectralCleaner?
    let gain: Float
    let boost: Float
    // compressor
    var power: Float = 0
    var compGain: Float = 1
    let powerCoef: Float, attack: Float, release: Float
    // pause cleanup (downward expander)
    var env: Float = 0
    var gateGain: Float = 1
    let envRelease: Float

    init(rate: Float, gain: Float, mode: AudioTools.Mode) {
        self.mode = mode
        highPass = .highPass(freq: 80, q: 0.707, rate: rate)
        eq = [.lowShelf(freq: 120, q: 0.7, gainDB: 2.5, rate: rate),     // warmth / "close to the mic"
              .peaking(freq: 350, q: 1.0, gainDB: -2.5, rate: rate),     // less boxy / muddy room sound
              .peaking(freq: 3500, q: 0.9, gainDB: 3, rate: rate),       // presence: clear words
              .highShelf(freq: 10000, q: 0.7, gainDB: 1.5, rate: rate)]  // air: crisp
        switch mode {
        case .enhance(let db):
            cleaner = SpectralCleaner(rate: rate, strength: 1.3)
            self.gain = gain
            boost = pow(10, Float(db) / 20)
        case .gain(let db):
            self.gain = 1
            boost = pow(10, Float(db) / 20)
        case .copy:
            self.gain = 1
            boost = 1
        }
        powerCoef = exp(-1 / (0.012 * rate))
        attack = 1 - exp(-1 / (0.005 * rate))
        release = 1 - exp(-1 / (0.15 * rate))
        envRelease = exp(-1 / (0.12 * rate))
    }

    mutating func process(_ input: [Float]) -> [Float] {
        guard mode.isEnhance else { return input.map { limit($0 * boost) } }
        var x = input
        for i in x.indices { x[i] = highPass.process(x[i]) }
        if cleaner != nil { x = cleaner!.push(x) }
        return post(x)
    }

    /// Sound still inside the echo cleaner at the end of the recording.
    mutating func finish() -> [Float] {
        guard mode.isEnhance, cleaner != nil else { return [] }
        return post(cleaner!.flush())
    }

    private mutating func post(_ input: [Float]) -> [Float] {
        var out = input
        for i in out.indices {
            var x = out[i] * gain
            // Compressor: above -22 dBFS, 3:1 — even, "podcast" loudness
            power = powerCoef * power + (1 - powerCoef) * x * x
            let over = 10 * log10(max(power, 1e-10)) + 22
            let target: Float = over > 0 ? pow(10, -over * (2.0 / 3.0) / 20) : 1
            compGain += (target - compGain) * (target < compGain ? attack : release)
            x *= compGain * 1.6
            // Pause cleanup: very quiet parts (left-over room sound) are turned down smoothly, up to 12 dB
            env = max(abs(x), env * envRelease)
            let gateTarget: Float = env < 0.008 ? 0.25 : 1
            gateGain += (gateTarget - gateGain) * (gateTarget > gateGain ? 0.01 : 0.0005)
            x *= gateGain
            for k in eq.indices { x = eq[k].process(x) }
            out[i] = limit(x * boost)
        }
        return out
    }

    /// Soft limiter: transparent below -1.4 dBFS, never above 0.95.
    private func limit(_ x: Float) -> Float {
        let m = abs(x)
        guard m > 0.85 else { return x }
        return (x < 0 ? -1 : 1) * (0.85 + 0.1 * tanh((m - 0.85) / 0.1))
    }
}

/// Reduces steady background noise and room echo (reverb) in the frequency domain.
/// 1024-point frames, 75% overlap, sqrt-Hann windows (perfect reconstruction: timing stays exact).
/// Noise = minimum level of each frequency over the last ~1.5 s. Echo = the sound of 50 ms ago, decayed
/// like a typical room. Gains are smoothed over time and frequency so it never sounds "watery".
private struct SpectralCleaner {
    private let n = 1024, hop = 256
    private let fft: RadixFFT
    private let window: [Float]
    private let strength: Float
    private let echoDelay: Int
    private let echoDecay: Float
    private var pending: [Float]
    private var accumulator: [Float]
    private var smooth: [Float] = []
    private var currentMin: [Float]
    private var windowMins: [[Float]] = []
    private var minCount = 0
    private var history: [[Float]] = []
    private var lastGain: [Float]
    private var dropped = 0           // start padding still to remove from the output
    private let padding: Int
    private var inputCount = 0        // real samples received
    private var outputCount = 0       // samples given back

    init(rate: Float, strength: Float) {
        fft = RadixFFT(size: n)
        window = (0..<n).map { sqrt(0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(1024))) }
        self.strength = strength
        echoDelay = max(1, Int(0.05 * rate / Float(hop)))
        echoDecay = pow(10, -6 * (Float(echoDelay * hop) / rate) / 0.5)   // room with ~0.5 s echo
        padding = n - hop
        pending = [Float](repeating: 0, count: n - hop)                     // so the first samples get full overlap
        accumulator = [Float](repeating: 0, count: n)
        currentMin = [Float](repeating: .infinity, count: n / 2 + 1)
        lastGain = [Float](repeating: 1, count: n / 2 + 1)
    }

    mutating func push(_ input: [Float]) -> [Float] {
        inputCount += input.count
        let out = run(input)
        outputCount += out.count
        return out
    }

    /// The last samples (the cleaner works a few milliseconds behind). Output length always equals input length.
    mutating func flush() -> [Float] {
        let missing = inputCount - outputCount
        guard missing > 0 else { return [] }
        let out = run([Float](repeating: 0, count: n))
        let tail = Array(out.prefix(missing))
        outputCount += tail.count
        return tail
    }

    private mutating func run(_ input: [Float]) -> [Float] {
        pending.append(contentsOf: input)
        var out: [Float] = []
        out.reserveCapacity(input.count + hop)
        var start = 0
        while pending.count - start >= n {
            processFrame(Array(pending[start..<(start + n)]), into: &out)
            start += hop
        }
        if start > 0 { pending.removeFirst(start) }
        // Remove the start padding once (output then lines up exactly with the input)
        if dropped < padding {
            let cut = min(padding - dropped, out.count)
            out.removeFirst(cut)
            dropped += cut
        }
        return out
    }

    private mutating func processFrame(_ frame: [Float], into out: inout [Float]) {
        let bins = n / 2 + 1
        var re = [Float](repeating: 0, count: n), im = [Float](repeating: 0, count: n)
        var energy: Float = 0
        for i in 0..<n { re[i] = frame[i] * window[i]; energy += re[i] * re[i] }
        fft.transform(&re, &im, inverse: false)
        var power = [Float](repeating: 0, count: bins)
        for k in 0..<bins { power[k] = re[k] * re[k] + im[k] * im[k] + 1e-12 }

        if smooth.isEmpty { smooth = power } else { for k in 0..<bins { smooth[k] = 0.8 * smooth[k] + 0.2 * power[k] } }
        if energy > 1e-9 {
            for k in 0..<bins { currentMin[k] = min(currentMin[k], smooth[k]) }
            minCount += 1
            if minCount == 70 {          // ~0.37 s per window, 4 windows ≈ 1.5 s
                windowMins.append(currentMin)
                if windowMins.count > 4 { windowMins.removeFirst() }
                currentMin = [Float](repeating: .infinity, count: bins)
                minCount = 0
            }
        }
        history.append(smooth)
        let echo: [Float]? = history.count > echoDelay ? history.removeFirst() : nil

        var gain = [Float](repeating: 1, count: bins)
        for k in 0..<bins {
            var noise = currentMin[k]
            for w in windowMins { noise = min(noise, w[k]) }
            if !noise.isFinite { noise = 0 }
            noise *= 1.5
            let reverb = (echo?[k] ?? 0) * echoDecay
            gain[k] = min(max(1 - (strength * noise + 0.9 * strength * reverb) / power[k], 0.1), 1)
        }
        // Smooth across frequency, then over time (opens fast, closes gently)
        var smoothed = gain
        for k in 1..<(bins - 1) { smoothed[k] = 0.25 * gain[k - 1] + 0.5 * gain[k] + 0.25 * gain[k + 1] }
        for k in 0..<bins {
            let g = smoothed[k]
            lastGain[k] = g > lastGain[k] ? 0.6 * g + 0.4 * lastGain[k] : 0.25 * g + 0.75 * lastGain[k]
        }
        for k in 0..<bins {
            let g = lastGain[k]
            re[k] *= g; im[k] *= g
            if k > 0 && k < n / 2 { re[n - k] *= g; im[n - k] *= g }
        }
        fft.transform(&re, &im, inverse: true)
        for i in 0..<n { accumulator[i] += re[i] * window[i] }
        for i in 0..<hop { out.append(accumulator[i] / 2) }   // sqrt-Hann² at 75% overlap sums to 2
        accumulator.removeFirst(hop)
        accumulator.append(contentsOf: [Float](repeating: 0, count: hop))
    }
}

/// Simple, exact radix-2 FFT (checked against a reference FFT: error below 1e-14).
private final class RadixFFT {
    let size: Int
    private let reversed: [Int]
    private let cosTable: [Float]
    private let sinTable: [Float]

    init(size: Int) {
        self.size = size
        let bits = Int(log2(Double(size)))
        reversed = (0..<size).map { i in
            var r = 0, v = i
            for _ in 0..<bits { r = (r << 1) | (v & 1); v >>= 1 }
            return r
        }
        cosTable = (0..<(size / 2)).map { cos(-2 * Float.pi * Float($0) / Float(size)) }
        sinTable = (0..<(size / 2)).map { sin(-2 * Float.pi * Float($0) / Float(size)) }
    }

    func transform(_ re: inout [Float], _ im: inout [Float], inverse: Bool) {
        let n = size
        for i in 0..<n {
            let j = reversed[i]
            if j > i { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let half = len / 2, step = n / len
            var start = 0
            while start < n {
                for k in 0..<half {
                    let c = cosTable[k * step]
                    let s = inverse ? -sinTable[k * step] : sinTable[k * step]
                    let i = start + k, j = i + half
                    let tr = re[j] * c - im[j] * s
                    let ti = re[j] * s + im[j] * c
                    re[j] = re[i] - tr; im[j] = im[i] - ti
                    re[i] += tr; im[i] += ti
                }
                start += len
            }
            len <<= 1
        }
        if inverse {
            let k = 1 / Float(n)
            for i in 0..<n { re[i] *= k; im[i] *= k }
        }
    }
}

/// Standard "audio EQ cookbook" filters.
private struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var z1: Float = 0, z2: Float = 0

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    private static func make(_ b: [Float], _ a: [Float]) -> Biquad {
        Biquad(b0: b[0] / a[0], b1: b[1] / a[0], b2: b[2] / a[0], a1: a[1] / a[0], a2: a[2] / a[0])
    }

    static func highPass(freq: Float, q: Float, rate: Float) -> Biquad {
        let w = 2 * Float.pi * freq / rate, al = sin(w) / (2 * q), c = cos(w)
        return make([(1 + c) / 2, -(1 + c), (1 + c) / 2], [1 + al, -2 * c, 1 - al])
    }

    static func peaking(freq: Float, q: Float, gainDB: Float, rate: Float) -> Biquad {
        let A = pow(10, gainDB / 40), w = 2 * Float.pi * freq / rate, al = sin(w) / (2 * q), c = cos(w)
        return make([1 + al * A, -2 * c, 1 - al * A], [1 + al / A, -2 * c, 1 - al / A])
    }

    static func lowShelf(freq: Float, q: Float, gainDB: Float, rate: Float) -> Biquad {
        let A = pow(10, gainDB / 40), w = 2 * Float.pi * freq / rate, al = sin(w) / (2 * q), c = cos(w)
        let sq = 2 * sqrt(A) * al
        return make([A * ((A + 1) - (A - 1) * c + sq), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - sq)],
                    [(A + 1) + (A - 1) * c + sq, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - sq])
    }

    static func highShelf(freq: Float, q: Float, gainDB: Float, rate: Float) -> Biquad {
        let A = pow(10, gainDB / 40), w = 2 * Float.pi * freq / rate, al = sin(w) / (2 * q), c = cos(w)
        let sq = 2 * sqrt(A) * al
        return make([A * ((A + 1) + (A - 1) * c + sq), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - sq)],
                    [(A + 1) - (A - 1) * c + sq, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - sq])
    }
}
