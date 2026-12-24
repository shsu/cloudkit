/// Watching without touching anything counts as use. The end of playback starts a fresh 5 minutes.
nonisolated enum IdleLock {
    /// Seconds since the last input and since playback stopped, which is nil if nothing has played.
    static func shouldLock(idle: Double, isPlaying: Bool, sincePlayback: Double?) -> Bool {
        // Negative after the clock was set back, and then only the input counts.
        let sincePlayback = sincePlayback.flatMap { $0 < 0 ? nil : $0 } ?? .infinity
        return !isPlaying && min(idle, sincePlayback) > 300
    }
}
