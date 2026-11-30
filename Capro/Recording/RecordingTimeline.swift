@preconcurrency import CoreMedia
import Foundation

/// Keeps track of pauses so every track (screen, mic, Mac audio, camera, mouse)
/// removes exactly the same paused time. Thread-safe.
///
/// "Host time" = the Mac's media clock (CMClockGetHostTimeClock), in seconds.
/// "Output time" = host time minus all pauses before it. Files are written in output time.
final class RecordingTimeline {
    private let lock = NSLock()
    private var pauses: [(start: Double, end: Double)] = []
    private var currentPauseStart: Double?

    var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return currentPauseStart != nil
    }

    func pause(atHost host: Double) {
        lock.lock(); defer { lock.unlock() }
        if currentPauseStart == nil { currentPauseStart = host }
    }

    func resume(atHost host: Double) {
        lock.lock(); defer { lock.unlock() }
        if let start = currentPauseStart {
            pauses.append((start, max(host, start)))
            currentPauseStart = nil
        }
    }

    /// How much paused time lies before `host`. Returns nil if `host` is inside a pause (drop that sample).
    func pausedOffset(beforeHost host: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        if let start = currentPauseStart, host >= start { return nil }
        var offset = 0.0
        for p in pauses {
            if host >= p.end {
                offset += p.end - p.start
            } else if host >= p.start {
                return nil
            }
        }
        return offset
    }

    /// Host time -> output time. nil while paused.
    func outputTime(forHost pts: CMTime) -> CMTime? {
        guard let offset = pausedOffset(beforeHost: pts.seconds) else { return nil }
        if offset == 0 { return pts }
        return CMTimeSubtract(pts, CMTime(seconds: offset, preferredTimescale: 1_000_000_000))
    }

    func outputSeconds(forHost host: Double) -> Double? {
        guard let offset = pausedOffset(beforeHost: host) else { return nil }
        return host - offset
    }

    /// All finished pauses, as (output time where it happened, length).
    func pauseMarks(relativeToOutputStart start: Double) -> [PauseMark] {
        lock.lock(); let all = pauses; lock.unlock()
        var removed = 0.0
        var marks: [PauseMark] = []
        for p in all {
            let at = p.start - removed - start
            let length = p.end - p.start
            marks.append(PauseMark(atSeconds: (max(0, at) * 100).rounded() / 100,
                                   pausedForSeconds: (length * 100).rounded() / 100))
            removed += length
        }
        return marks
    }
}

/// Small helpers for moving sample buffers in time.
enum SampleTiming {
    /// The Mac's host clock, the one ScreenCaptureKit uses.
    static let hostClock = CMClockGetHostTimeClock()

    /// Converts a timestamp from a capture session's clock to the host clock.
    static func toHost(_ time: CMTime, from clock: CMClock?) -> CMTime {
        guard let clock, clock !== hostClock else { return time }
        return CMSyncConvertTime(time, from: clock, to: hostClock)
    }

    /// Returns a copy of the sample buffer with every timestamp shifted by `delta`.
    static func shifted(_ buffer: CMSampleBuffer, by delta: CMTime) -> CMSampleBuffer? {
        if delta == .zero { return buffer }
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr
        else { return nil }
        for i in timings.indices {
            timings[i].presentationTimeStamp = CMTimeAdd(timings[i].presentationTimeStamp, delta)
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = CMTimeAdd(timings[i].decodeTimeStamp, delta)
            }
        }
        var out: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
                                                           sampleBuffer: buffer,
                                                           sampleTimingEntryCount: count,
                                                           sampleTimingArray: &timings,
                                                           sampleBufferOut: &out)
        return status == noErr ? out : nil
    }
}
