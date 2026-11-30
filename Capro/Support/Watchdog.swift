import Foundation

/// Watches a counter (for example "frames written"). If the counter does not change
/// for `timeout` seconds, `onStall` is called once and the watchdog stops.
/// Used by every long job so nothing can hang forever.
final class Watchdog {
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var lastValue: Int64 = .min
    private var lastChange = Date()

    init(timeout: TimeInterval, queue: DispatchQueue) {
        self.timeout = timeout
        self.queue = queue
    }

    /// `progress` and `onStall` are called on `queue`.
    func start(progress: @escaping () -> Int64, onStall: @escaping (TimeInterval) -> Void) {
        stop()
        lastValue = .min
        lastChange = Date()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let value = progress()
            if value != self.lastValue {
                self.lastValue = value
                self.lastChange = Date()
                return
            }
            let stalledFor = Date().timeIntervalSince(self.lastChange)
            if stalledFor >= self.timeout {
                self.stop()
                onStall(stalledFor)
            }
        }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

struct TimeoutError: LocalizedError {
    let what: String
    let seconds: Double
    var errorDescription: String? { "\(what) did not finish within \(Int(seconds)) seconds." }
}

/// Lets exactly one caller "win". Used to make sure a continuation is resumed only once.
final class OnceFlag {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Runs an async job, but gives up with a TimeoutError after `seconds`,
/// even if the job itself never returns.
func withTimeout<T>(seconds: Double, what: String, _ operation: @escaping () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        let once = OnceFlag()
        let task = Task {
            do {
                let value = try await operation()
                if once.claim() { continuation.resume(returning: value) }
            } catch {
                if once.claim() { continuation.resume(throwing: error) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            if once.claim() {
                task.cancel()
                continuation.resume(throwing: TimeoutError(what: what, seconds: seconds))
            }
        }
    }
}

// These types guard their own state with locks or serial queues, so they are safe to share
// between threads. Marking them tells Swift so (and removes most "Sendable" warnings).
extension Watchdog: @unchecked Sendable {}
extension OnceFlag: @unchecked Sendable {}
extension RecordingTimeline: @unchecked Sendable {}
extension MouseEventLogger: @unchecked Sendable {}
extension RecordingSession: @unchecked Sendable {}
extension CameraManager: @unchecked Sendable {}
extension CameraWriter: @unchecked Sendable {}
extension ScreenPreview: @unchecked Sendable {}
extension RenderSnapshot: @unchecked Sendable {}
extension RenderState: @unchecked Sendable {}
extension ErrorLog: @unchecked Sendable {}
