import Foundation

/// Read once when a file is added, because reading it later would need a download.
nonisolated struct MediaInfo: Codable, Hashable, Sendable {
    var duration: Double?
    var width: Int?
    var height: Int?
    var video: String?
    var audio: String?
}

/// Turns the four-character code in a media file into a name people know.
nonisolated func codecName(_ code: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
    let text = String(decoding: bytes, as: UTF8.self)
    return switch text {
    case "hvc1", "hev1": "HEVC"
    case "avc1", "avc3": "H.264"
    case "av01": "AV1"
    case "apcn": "ProRes 422"
    case "apch": "ProRes 422 HQ"
    case "ap4h": "ProRes 4444"
    case "aac ": "AAC"
    case ".mp3": "MP3"
    case "alac": "Apple Lossless"
    case "lpcm": "PCM"
    case "flac": "FLAC"
    case "ac-3": "Dolby Digital"
    case "ec-3": "Dolby Digital Plus"
    default: bytes.allSatisfy { (32...126).contains($0) } ? text.trimmingCharacters(in: .whitespaces) : "Unknown"
    }
}

nonisolated func bitrateText(_ bits: Double) -> String {
    bits >= 1_000_000 ? String(format: "%.1f Mbps", bits / 1_000_000) : String(format: "%.0f kbps", bits / 1000)
}

/// A player reports a time that it doesn't know yet as "not a number".
nonisolated func lengthText(_ seconds: Double) -> String {
    guard let total = Int(exactly: seconds.rounded()) else { return "--:--" }
    let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}

nonisolated func leftText(_ seconds: Double) -> String {
    let minutes = Int(seconds / 60)
    if minutes < 1 { return "Less than 1 min left" }
    return minutes < 60 ? "\(minutes) min left" : "\(minutes / 60) h \(minutes % 60) min left"
}

/// Where to start again, or nil for the beginning. The last 5% usually means credits or finished.
nonisolated func resumePoint(stopped: Double, duration: Double) -> Double? {
    guard stopped.isFinite, stopped >= 10 else { return nil }
    guard duration.isFinite else { return stopped }
    return duration >= 60 && stopped < duration * 0.95 ? stopped : nil
}
