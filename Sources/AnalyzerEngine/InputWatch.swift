import Foundation

/// Decides what to do when macOS says an audio input's configuration changed. macOS posts
/// that notice for many reasons, including right after an input starts, while the input
/// carries on working. Restarting on every notice can loop forever (each restart causes
/// another notice), so the input is restarted only when it really stopped or changed.
public enum InputWatch {
    /// What the input is running at.
    public struct Format: Equatable, Sendable {
        public var sampleRate: Double
        public var channels: Int
        public init(sampleRate: Double, channels: Int) { self.sampleRate = sampleRate; self.channels = channels }
    }

    /// Whether to restart, given what the input was started with and what it reports now.
    public static func needsRestart(running: Bool, startedWith: Format?, now: Format?) -> Bool {
        guard running, let startedWith, let now else { return true }
        return startedWith != now
    }

    /// Wait this long after a notice before looking: they come in bursts.
    public static let settle = 0.5
}

/// Counts restarts so a device that keeps changing is reported instead of restarted forever.
public struct RestartGuard: Sendable {
    public let limit: Int
    public let window: TimeInterval
    private var times: [Date] = []

    public init(limit: Int = 5, window: TimeInterval = 10) {
        self.limit = limit
        self.window = window
    }

    /// Records a restart at `now` and says whether it's allowed: no more than `limit` in `window` seconds.
    public mutating func allow(now: Date = Date()) -> Bool {
        times.removeAll { now.timeIntervalSince($0) > window }
        guard times.count < limit else { return false }
        times.append(now)
        return true
    }

    public mutating func reset() { times.removeAll() }
}
