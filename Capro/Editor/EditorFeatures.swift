@preconcurrency import AVFoundation
import Foundation

// MARK: - Voice enhancer + volume boost

extension EditorModel {
    /// Index of the microphone track in raw.mov (nil if the recording has no mic).
    var micTrackIndex: Int? { audioKinds.firstIndex(of: "mic") }

    /// The processed mic file for the current settings (nil = the original microphone is used).
    var processedMicURL: URL? {
        AudioTools.processedName(enhance: settings.audioEnhance, boostDB: settings.audioBoostDB)
            .map { folder.appendingPathComponent($0) }
    }

    /// Called when "Enhance voice" or the volume boost changes. Makes the processed file if needed.
    func audioEnhanceChanged() {
        if isLoading {
            Task { @MainActor in
                while self.isLoading { try? await Task.sleep(nanoseconds: 200_000_000) }
                self.audioEnhanceChanged()
            }
            return
        }
        enhanceTask?.cancel()
        enhanceTask = nil
        guard let url = processedMicURL else {
            enhanceProgress = nil
            scheduleRebuild()
            return
        }
        if FileManager.default.fileExists(atPath: url.path) { scheduleRebuild() } else { startEnhancing() }
    }

    func startEnhancing() {
        guard let out = processedMicURL else { return }
        guard let index = micTrackIndex else {
            report("This recording has no microphone sound to enhance.")
            settings.audioEnhance = false
            settings.audioBoostDB = 0
            return
        }
        let mode: AudioTools.Mode = settings.audioEnhance
            ? .enhance(boostDB: settings.audioBoostDB) : .gain(boostDB: settings.audioBoostDB)
        let raw = folder.appendingPathComponent(ProjectStore.rawVideoName)
        let temp = folder.appendingPathComponent("mic-working-\(UUID().uuidString.prefix(6)).caf")
        let folder = self.folder
        enhanceProgress = 0
        ErrorLog.shared.note("Processing voice: \(out.lastPathComponent)")
        enhanceTask = Task { @MainActor in
            // Wait a moment: dragging the volume slider should only process once, at the end.
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            do {
                try await AudioTools.process(rawURL: raw, trackIndex: index, mode: mode, outURL: temp) { p in
                    Task { @MainActor in
                        // Ignore a cancelled run's last updates (the panel stayed on "Processing 100%").
                        guard !Task.isCancelled, self.enhanceTask != nil else { return }
                        self.enhanceProgress = p
                    }
                }
                if Task.isCancelled { try? FileManager.default.removeItem(at: temp); return }
                try? FileManager.default.removeItem(at: out)
                try FileManager.default.moveItem(at: temp, to: out)
                // Keep the folder tidy: remove processed files for other settings
                let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                for f in files where (f.hasPrefix(AudioTools.processedPrefix) || f.hasPrefix(AudioTools.legacyPrefix))
                    && f != out.lastPathComponent {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
                }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("mic-enhanced.caf"))
                ErrorLog.shared.note("Voice processed")
                self.enhanceProgress = nil
                self.enhanceTask = nil
                self.scheduleRebuild()
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: temp)
                if self.enhanceTask == nil { self.enhanceProgress = nil }
            } catch {
                try? FileManager.default.removeItem(at: temp)
                self.enhanceProgress = nil
                self.enhanceTask = nil
                self.report("Could not process the voice: \(error.localizedDescription)")
                self.settings.audioEnhance = false
            }
        }
    }

    func cancelEnhancing() {
        enhanceTask?.cancel()
        enhanceTask = nil
        enhanceProgress = nil
        settings.audioEnhance = false
        settings.audioBoostDB = 0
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
                    // Write to a temporary file and only keep it once it's complete: a half-written copy
                    // (app quit, window closed) used to make every later transcript stop part-way.
                    let temp = folder.appendingPathComponent("mic-copy-\(UUID().uuidString.prefix(6)).caf")
                    do {
                        try await AudioTools.process(rawURL: raw, trackIndex: index, mode: .copy, outURL: temp) { p in
                            Task { @MainActor in self.transcriptProgress = p * 0.2 }
                        }
                        try Task.checkCancellation()
                        try FileManager.default.moveItem(at: temp, to: micURL)
                    } catch {
                        try? FileManager.default.removeItem(at: temp)
                        throw error
                    }
                    for old in AudioTools.legacyNames {
                        try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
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

    /// IDs of all deleted words, worked out in one pass (words and cuts are both in time order).
    /// The transcript panel used to test every word against every cut several times per redraw.
    func removedWordIDs() -> Set<Int> {
        guard let words = transcript?.words, !settings.removedClips.isEmpty else { return [] }
        // Join overlapping cuts so one forward walk is enough.
        var ranges: [ClipRange] = []
        for r in settings.removedClips.sorted(by: { $0.start < $1.start }) {
            if let last = ranges.last, r.start <= last.end {
                ranges[ranges.count - 1].end = max(last.end, r.end)
            } else {
                ranges.append(r)
            }
        }
        var result = Set<Int>()
        var j = 0
        for w in words.sorted(by: { $0.start < $1.start }) {
            let mid = (w.start + w.end) / 2
            while j < ranges.count && ranges[j].end < mid { j += 1 }
            if j < ranges.count && ranges[j].contains(mid) { result.insert(w.id) }
        }
        return result
    }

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
            var start = max(0, first.start - 0.02), end = min(duration, last.end + 0.02)
            guard end - start > 0.05 else { continue }
            // Cuts closer than 0.05 s become one cut. The timeline ignores split points that close together,
            // so a tiny kept piece between two cuts was really cut while the transcript still showed it kept.
            let touching = s.removedClips.filter { $0.start < end + 0.05 && start < $0.end + 0.05 }
            if !touching.isEmpty {
                start = min(start, touching.map(\.start).min() ?? start)
                end = max(end, touching.map(\.end).max() ?? end)
                s.removedClips.removeAll { $0.start < end + 0.05 && start < $0.end + 0.05 }
            }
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
