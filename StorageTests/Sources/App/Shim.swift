import Foundation
extension URL { func startAccessingSecurityScopedResource() -> Bool { false }; func stopAccessingSecurityScopedResource() {} }
enum Media { case photo, video, audio }
extension Item { var media: Media? { name.hasSuffix(".jpg") ? .photo : name.hasSuffix(".mp4") ? .video : nil } }
extension MediaInfo { static func read(_ u: URL) async -> MediaInfo? { u.pathExtension == "mp4" ? MediaInfo(duration: 600, width: 1920, height: 1080, video: "HEVC") : nil } }
enum Thumbnail { static func make(_ u: URL) async -> Data? { u.pathExtension == "jpg" ? Data("thumb".utf8) : nil } }
/// Linux doesn't know this key, so the store there takes the space as unlimited. The tests set their own.
extension URLResourceKey { static let volumeAvailableCapacityForImportantUsageKey = URLResourceKey(rawValue: "NSURLVolumeAvailableCapacityForImportantUsageKey") }
extension URLResourceValues { var volumeAvailableCapacityForImportantUsage: Int64? { nil } }
