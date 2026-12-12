@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

/// One spoken word with its time in raw.mov (seconds).
struct TranscriptWord: Codable, Identifiable, Hashable {
    var id: Int
    var text: String
    var start: Double
    var end: Double
}

struct TranscriptFile: Codable {
    var language: String
    var words: [TranscriptWord]
}

/// Turns the microphone into text with Apple's built-in speech recognition (on this Mac when possible).
enum Transcriber {
    static let fileName = "transcript.json"

    static func load(folder: URL) -> TranscriptFile? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              var file = try? JSONDecoder().decode(TranscriptFile.self, from: data) else { return nil }
        file.words = file.words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return file.words.isEmpty ? nil : file
    }

    static func save(_ transcript: TranscriptFile, folder: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(transcript) {
            try? data.write(to: folder.appendingPathComponent(fileName), options: .atomic)
        }
    }

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
        }
    }

    static let permissionHelp = "Capro needs Speech Recognition to make a transcript. Open System Settings → Privacy & Security → Speech Recognition → turn Capro ON, then try again."

    /// Transcribes a mono audio file that starts at raw.mov time 0.
    /// Long audio is always done in pieces (5 minutes on this Mac, 50 seconds with Apple's servers, which
    /// stop at about a minute). Before, a whole 2-hour file went to on-device recognition in one go: no
    /// progress for the whole time, and any single error threw all the work away.
    /// Pieces overlap a little, so a word that crosses a cut is heard whole once.
    static func transcribe(audioURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptFile {
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            throw RecorderError.setup("Speech recognition is not available right now. Check your internet connection, or turn on Dictation in System Settings → Keyboard.")
        }
        let file = try AVAudioFile(forReading: audioURL)
        let rate = file.processingFormat.sampleRate
        let total = Double(file.length) / rate
        let onDevice = recognizer.supportsOnDeviceRecognition
        let piece = onDevice ? 300.0 : 50.0
        let overlap = 1.5

        var words: [TranscriptWord] = []
        if total <= piece + 5 {
            try Task.checkCancellation()
            words = try await recognize(url: audioURL, offset: 0, recognizer: recognizer, onDevice: onDevice,
                                        timeout: max(120, total * 3))
            progress(1)
        } else {
            var start = 0.0
            let temp = FileManager.default.temporaryDirectory
            while start < total {
                try Task.checkCancellation()
                let end = min(total, start + piece)
                // Audio for this piece: a little before and after, so words on the cut are complete.
                let from = max(0, start - overlap)
                let to = min(total, end + overlap)
                let chunkURL = temp.appendingPathComponent("capro-chunk-\(UUID().uuidString).caf")
                try writeChunk(from: file, start: from, length: to - from, to: chunkURL)
                defer { try? FileManager.default.removeItem(at: chunkURL) }
                let part = try await recognize(url: chunkURL, offset: from, recognizer: recognizer, onDevice: onDevice,
                                               timeout: max(120, (to - from) * 3))
                // Keep each word once: the piece that owns the moment it starts.
                let isLast = end >= total
                words.append(contentsOf: part.filter { $0.start >= start && (isLast || $0.start < end) })
                start = end
                progress(min(1, start / total))
            }
        }
        try Task.checkCancellation()
        words = words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        words.sort { $0.start < $1.start }
        for i in words.indices { words[i].id = i }
        return TranscriptFile(language: recognizer.locale.identifier, words: words)
    }

    private static func writeChunk(from file: AVAudioFile, start: Double, length: Double, to url: URL) throws {
        let rate = file.processingFormat.sampleRate
        file.framePosition = AVAudioFramePosition(start * rate)
        let frames = AVAudioFrameCount(length * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return }
        try file.read(into: buffer, frameCount: frames)
        let out = try AVAudioFile(forWriting: url, settings: file.processingFormat.settings,
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        try out.write(from: buffer)
    }

    private static func recognize(url: URL, offset: Double, recognizer: SFSpeechRecognizer,
                                  onDevice: Bool, timeout: Double) async throws -> [TranscriptWord] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = onDevice
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation

        try Task.checkCancellation()
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[TranscriptWord], Error>) in
                let once = OnceFlag()
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        guard once.claim() else { return }
                        let words = result.bestTranscription.segments.enumerated().map { index, seg in
                            TranscriptWord(id: index, text: seg.substring,
                                           start: offset + seg.timestamp,
                                           end: offset + seg.timestamp + max(seg.duration, 0.08))
                        }
                        continuation.resume(returning: words)
                    } else if let error {
                        guard once.claim() else { return }
                        // "No speech detected" is not a failure: just no words in this piece.
                        let text = error.localizedDescription.lowercased()
                        if text.contains("no speech") { continuation.resume(returning: []) }
                        else if box.isCancelled { continuation.resume(throwing: CancellationError()) }
                        else { continuation.resume(throwing: error) }
                    }
                }
                box.set(task)
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    guard once.claim() else { return }
                    box.cancel()
                    continuation.resume(throwing: RecorderError.setup("Transcription took too long (over \(Int(timeout)) s) and was stopped."))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Holds the running recognition. Cancel can arrive before the task exists: it is then cancelled the
/// moment it is stored (before, that Cancel was lost and the whole recognition ran anyway).
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: SFSpeechRecognitionTask?
    private var cancelled = false

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func set(_ newTask: SFSpeechRecognitionTask) {
        lock.lock(); task = newTask; let cancel = cancelled; lock.unlock()
        if cancel { newTask.cancel() }
    }

    func cancel() {
        lock.lock(); cancelled = true; let current = task; lock.unlock()
        current?.cancel()
    }
}
