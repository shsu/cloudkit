import Foundation

/// Where a video or recording stopped. A finished one keeps its record, so an older copy can't bring its position back.
nonisolated struct Position: Codable, Hashable, Sendable {
    var seconds: Double
    /// 0 if the player didn't know it yet.
    var duration: Double
    var saved: Date

    /// The player reports unknown times as "not a number", which JSON can't hold.
    init(seconds: Double, duration: Double, saved: Date) {
        self.seconds = seconds.isFinite ? seconds : 0
        self.duration = duration.isFinite ? duration : 0
        self.saved = saved
    }

    var resume: Double? { resumePoint(stopped: seconds, duration: duration > 0 ? duration : .nan) }
}
