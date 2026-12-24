/// Watching without touching anything counts as use. The end of playback starts a fresh 5 minutes.
nonisolated enum IdleLock {
    /// Seconds since the last input and since playback stopped, which is nil if nothing has played.
    static func shouldLock(idle: Double, isPlaying: Bool, sincePlayback: Double?) -> Bool {
        !isPlaying && min(idle, sincePlayback ?? .infinity) > 300
    }
}
