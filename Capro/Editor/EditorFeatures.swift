@preconcurrency import AVFoundation
import Foundation

// MARK: - Voice enhancer

extension EditorModel {
    /// Index of the microphone track in raw.mov (nil if the recording has no mic).
    var micTrackIndex: Int? { audioKinds.firstIndex(of: "mic") }

    /// Called when "Enhance voice" is switched on/off.
    func audioEnhanceChanged() {
        if isLoading {
            // Still opening: the audio tracks are not known yet. Make the file afterwards if it is missing.
            Task { @MainActor in
                while self.isLoading { try? await Task.sleep(nanoseconds: 200_000_000) }
                if self.settings.audioEnhance,
                   !FileManager.default.fileExists(atPath: self.folder.appendingPathComponent(AudioTools.enhancedName).path) {
                    self.startEnhancing()
                }
            }
            return
        }
        let url = folder.appendingPathComponent(AudioTools.enhancedName)
        if settings.audioEnhance && !FileManager.default.fileExists(atPath: url.path) {
            startEnhancing()
        } else {
            scheduleRebuild()
        }
    }

    func startEnhancing() {
        guard enhanceTask == nil else { return }
        guard let index = micTrackIndex else {
            report("This recording has no microphone sound to enhance.")
            settings.audioEnhance = false
            return
        }
        let raw = folder.appendingPathComponent(ProjectStore.rawVideoName)
        let out = folder.appendingPathComponent(AudioTools.enhancedName)
        let temp = folder.appendingPathComponent("mic-enhanced-working.caf")
        enhanceProgress = 0
        ErrorLog.shared.note("Enhancing voice")
        enhanceTask = Task { @MainActor in
            defer { self.enhanceTask = nil; self.enhanceProgress = nil }
            do {
                try await AudioTools.process(rawURL: raw, trackIndex: index, mode: .enhance, outURL: temp) { p in
                    Task { @MainActor in self.enhanceProgress = p }
                }
                try? FileManager.default.removeItem(at: out)
                try FileManager.default.moveItem(at: temp, to: out)
                ErrorLog.shared.note("Voice enhanced")
                self.scheduleRebuild()
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: temp)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                self.report("Could not enhance the voice: \(error.localizedDescription)")
                self.settings.audioEnhance = false
            }
        }
    }

    func cancelEnhancing() {
        enhanceTask?.cancel()
        settings.audioEnhance = false
    }
}

// MARK: - Transcript (delete words = cut them from the video)

extension EditorModel {
    func makeTranscript() {
        guard transcriptTask == nil else { return }
        guard let index = micTrackIndex ?? (audioKinds.isEmpty ? nil : 0) else {
            transcriptMessage = "This recording has no sound to transcribe."
            return
        }
        transcriptMessage = nil
        transcriptProgress = 0
        let raw = folder.appendingPathComponent(ProjectStore.rawVideoName)
        let micURL = folder.appendingPathComponent(AudioTools.micCopyName)
        let folder = self.folder
        transcriptTask = Task { @MainActor in
            defer { self.transcriptTask = nil; self.transcriptProgress = nil }
            guard await Transcriber.requestPermission() else {
                self.transcriptMessage = Transcriber.permissionHelp
                return
            }
            do {
                if !FileManager.default.fileExists(atPath: micURL.path) {
                    try await AudioTools.process(rawURL: raw, trackIndex: index, mode: .copy, outURL: micURL) { p in
                        Task { @MainActor in self.transcriptProgress = p * 0.2 }
                    }
                }
                let result = try await Transcriber.transcribe(audioURL: micURL) { p in
                    Task { @MainActor in self.transcriptProgress = 0.2 + p * 0.8 }
                }
                Transcriber.save(result, folder: folder)
                self.transcript = result
                self.selectedWordIDs = []
                if result.words.isEmpty { self.transcriptMessage = "No speech was found in this recording." }
            } catch is CancellationError {
                self.transcriptMessage = "Transcription cancelled."
            } catch {
                self.transcriptMessage = "Could not make the transcript: \(error.localizedDescription)"
                ErrorLog.shared.log(self.transcriptMessage!, projectFolder: folder)
            }
        }
    }

    func cancelTranscript() { transcriptTask?.cancel() }

    func isRemoved(_ word: TranscriptWord) -> Bool {
        let mid = (word.start + word.end) / 2
        return settings.removedClips.contains { $0.contains(mid) }
    }

    func toggleSelection(_ word: TranscriptWord) {
        if selectedWordIDs.contains(word.id) { selectedWordIDs.remove(word.id) } else { selectedWordIDs.insert(word.id) }
    }

    /// Selected words grouped into runs of neighbouring words (each run becomes one cut).
    private func selectedRuns() -> [[TranscriptWord]] {
        guard let words = transcript?.words else { return [] }
        var runs: [[TranscriptWord]] = []
        var current: [TranscriptWord] = []
        for w in words {
            if selectedWordIDs.contains(w.id) { current.append(w) }
            else if !current.isEmpty { runs.append(current); current = [] }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// Cuts the selected words out of the video (shown as deleted pieces on the timeline; undo works).
    func deleteSelectedWords() {
        var s = settings
        for run in selectedRuns() {
            guard let first = run.first, let last = run.last else { continue }
            let start = max(0, first.start - 0.02), end = min(duration, last.end + 0.02)
            guard end - start > 0.05 else { continue }
            for t in [start, end] where !s.splits.contains(where: { abs($0 - t) < 0.03 }) { s.splits.append(t) }
            s.splits.sort()
            s.removedClips.append(ClipRange(start: start, end: end))
        }
        settings = s
        selectedWordIDs = []
    }

    /// Brings the selected (deleted) words back.
    func restoreSelectedWords() {
        guard let words = transcript?.words else { return }
        var s = settings
        for w in words where selectedWordIDs.contains(w.id) {
            let mid = (w.start + w.end) / 2
            let gone = s.removedClips.filter { $0.contains(mid) }
            s.removedClips.removeAll { $0.contains(mid) }
            // Remove the split points that only existed for these cuts
            for r in gone {
                s.splits.removeAll { t in
                    (abs(t - r.start) < 0.03 || abs(t - r.end) < 0.03)
                        && !s.removedClips.contains { abs($0.start - t) < 0.03 || abs($0.end - t) < 0.03 }
                }
            }
        }
        settings = s
        selectedWordIDs = []
    }

    /// Selects "um", "uh", "erm"… so you can delete them in one click.
    func selectFillerWords() {
        let fillers: Set<String> = ["um", "umm", "uh", "uhh", "erm", "er", "ah", "hmm", "mm", "uhm"]
        guard let words = transcript?.words else { return }
        selectedWordIDs = Set(words.filter {
            let clean = $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            return fillers.contains(clean) && !isRemoved($0)
        }.map(\.id))
    }
}

// MARK: - My presets (saved looks you can reuse on any recording)

struct SavedLook: Codable, Identifiable {
    var id = UUID()
    var name: String
    var settings: RenderSettings
}

enum SavedLooks {
    private static let key = "editor.myLooks"

    static func all() -> [SavedLook] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SavedLook].self, from: data)) ?? []
    }

    static func store(_ looks: [SavedLook]) {
        if let data = try? JSONEncoder().encode(looks) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension EditorModel {
    /// Saves the current look (background, cursor, camera, zoom style, colors, audio…) under a name.
    func saveLook(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var looks = SavedLooks.all().filter { $0.name != clean }     // same name = replace
        looks.append(SavedLook(name: clean, settings: settings))
        SavedLooks.store(looks)
        objectWillChange.send()
    }

    /// Applies a saved look but keeps this recording's own edits (trim, cuts).
    func applyLook(_ look: SavedLook) {
        var s = look.settings
        let mine = settings
        s.trimStart = mine.trimStart
        s.trimEnd = mine.trimEnd
        s.splits = mine.splits
        s.removedClips = mine.removedClips
        s.editorInitialized = mine.editorInitialized
        s.rulesVersion = mine.rulesVersion
        settings = s
    }

    func deleteLook(_ look: SavedLook) {
        SavedLooks.store(SavedLooks.all().filter { $0.id != look.id })
        objectWillChange.send()
    }
}

// MARK: - Timeline zoom (slider + trackpad pinch)

extension EditorModel {
    static let timelineZoomRange: ClosedRange<Double> = 1...80
    func setTimelineZoom(_ value: Double) {
        timelineZoom = min(max(value, Self.timelineZoomRange.lowerBound), Self.timelineZoomRange.upperBound)
    }
}
