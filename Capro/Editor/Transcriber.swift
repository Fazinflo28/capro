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
    /// Long audio is done in 50-second pieces when on-device recognition is not available.
    static func transcribe(audioURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptFile {
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            throw RecorderError.setup("Speech recognition is not available right now. Check your internet connection, or turn on Dictation in System Settings → Keyboard.")
        }
        let file = try AVAudioFile(forReading: audioURL)
        let rate = file.processingFormat.sampleRate
        let total = Double(file.length) / rate
        let onDevice = recognizer.supportsOnDeviceRecognition

        var words: [TranscriptWord] = []
        if onDevice || total <= 55 {
            words = try await recognize(url: audioURL, offset: 0, recognizer: recognizer, onDevice: onDevice,
                                        timeout: max(90, total * 2))
            progress(1)
        } else {
            // Cut into 50 s pieces (with 1 s overlap ignored) and recognize each one.
            let piece = 50.0
            var start = 0.0
            let temp = FileManager.default.temporaryDirectory
            while start < total {
                if Task.isCancelled { throw CancellationError() }
                let length = min(piece, total - start)
                let chunkURL = temp.appendingPathComponent("capro-chunk-\(UUID().uuidString).caf")
                try writeChunk(from: file, start: start, length: length, to: chunkURL)
                defer { try? FileManager.default.removeItem(at: chunkURL) }
                var part = try await recognize(url: chunkURL, offset: start, recognizer: recognizer, onDevice: false,
                                               timeout: 120)
                for i in part.indices { part[i].id = words.count + i }
                words.append(contentsOf: part)
                start += length
                progress(min(1, start / total))
            }
        }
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

        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[TranscriptWord], Error>) in
                let once = OnceFlag()
                box.task = recognizer.recognitionTask(with: request) { result, error in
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
                        else { continuation.resume(throwing: error) }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    guard once.claim() else { return }
                    box.task?.cancel()
                    continuation.resume(throwing: RecorderError.setup("Transcription took too long (over \(Int(timeout)) s) and was stopped."))
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}

private final class TaskBox: @unchecked Sendable {
    var task: SFSpeechRecognitionTask?
}
