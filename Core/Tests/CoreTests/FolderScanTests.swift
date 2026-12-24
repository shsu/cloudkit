import Foundation
import Testing

@testable import Core

/// Makes real files in its own folder and removes them at the end.
@Suite final class FolderScanTests {
    private let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: base) }

    @discardableResult private func file(_ path: String) throws -> URL {
        let url = base.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func link(_ path: String, to target: String) throws -> URL {
        let url = base.appending(path: path)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: base.appending(path: target))
        return url
    }

    private func scan(_ paths: String...) -> FolderScan {
        FolderScan.scan(paths.map { base.appending(path: $0) }) { $0.pathExtension == "app" }
    }

    private func paths(_ scan: FolderScan) -> [String] { scan.files.map { ($0.folder + [$0.url.lastPathComponent]).joined(separator: "/") } }

    @Test func listsNestedFoldersBeforeTheirContents() throws {
        for path in ["Trip/Day 1/Morning/a.mp4", "Trip/Day 1/b.mp4", "Trip/c.mp4", "loose.txt"] { try file(path) }
        try FileManager.default.createDirectory(at: base.appending(path: "Trip/Empty"), withIntermediateDirectories: false)
        let found = scan("Trip", "loose.txt")
        #expect(found.folders == [["Trip"], ["Trip", "Day 1"], ["Trip", "Day 1", "Morning"], ["Trip", "Empty"]])
        #expect(paths(found) == ["Trip/Day 1/Morning/a.mp4", "Trip/Day 1/b.mp4", "Trip/c.mp4", "loose.txt"])
        #expect(found.skipped == 0 && found.unreadable.isEmpty)
        #expect(try found.files.map { try Data(contentsOf: $0.url) } == Array(repeating: Data("x".utf8), count: 4))
    }

    /// Each kind counts once, inside a folder and when dropped itself. Nothing inside a skipped folder is listed.
    @Test(arguments: [".hidden", ".git", "Tool.app", "file link", "folder link", "broken link"])
    func skipsAndCounts(name: String) throws {
        for path in ["Trip/a.mp4", "Trip/.hidden", "Trip/.git/config", "Trip/Tool.app/Contents/x", "Other/b.mp4"] { try file(path) }
        _ = try link("Trip/file link", to: "Other/b.mp4")
        _ = try link("Trip/folder link", to: "Other")
        _ = try link("Trip/broken link", to: "nowhere")

        let dropped = scan("Trip/\(name)")
        #expect(dropped.skipped == 1 && dropped.files.isEmpty && dropped.folders.isEmpty && dropped.unreadable.isEmpty)

        let inside = scan("Trip")
        #expect(inside.skipped == 6 && inside.folders == [["Trip"]] && paths(inside) == ["Trip/a.mp4"] && inside.unreadable.isEmpty)
    }

    /// With a slash at the end, the system would follow the link.
    @Test func aDroppedFolderLinkWithASlashIsStillALink() throws {
        try file("Other/b.mp4")
        let url = URL(filePath: try link("link", to: "Other").path + "/", directoryHint: .isDirectory)
        let found = FolderScan.scan([url]) { _ in false }
        #expect(found.skipped == 1 && found.files.isEmpty && found.folders.isEmpty)
    }

    @Test func numbersDroppedFoldersWithEqualNames() throws {
        for path in ["1/Trip/a", "2/trip/b", "3/Trip 2/c", "4/Trip/Trip/d", "5/Trip"] { try file(path) }
        let found = scan("1/Trip", "2/trip", "3/Trip 2", "4/Trip", "5/Trip")
        #expect(found.folders == [["Trip"], ["trip 2"], ["Trip 2 2"], ["Trip 3"], ["Trip 3", "Trip"]])
        #expect(paths(found) == ["Trip/a", "trip 2/b", "Trip 2 2/c", "Trip 3/Trip/d", "Trip"], "a file is named when it is added")
    }

    @Test func reportsWhatItCannotReadAndGoesOn() throws {
        for path in ["Trip/a.mp4", "Trip/gone/x", "Trip/z.mp4", "last.txt"] { try file(path) }
        // Deletes one folder after it was found and before it is read.
        let urls = ["missing.txt", "Trip", "last.txt"].map { base.appending(path: $0) }
        let found = FolderScan.scan(urls) { url in
            if url.lastPathComponent == "gone" { try? FileManager.default.removeItem(at: url) }
            return false
        }
        #expect(found.unreadable == ["missing.txt", "gone"])
        #expect(found.folders == [["Trip"]] && paths(found) == ["Trip/a.mp4", "Trip/z.mp4", "last.txt"] && found.skipped == 0)
    }

    @Test(.enabled(if: geteuid() != 0, "root can read everything")) func reportsEntriesWithoutPermission() throws {
        for path in ["Trip/a.mp4", "Trip/private.mp4", "Trip/private/x"] { try file(path) }
        let closed = ["Trip/private.mp4", "Trip/private"].map { base.appending(path: $0).path }
        for path in closed { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path) }
        defer { for path in closed { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) } }
        let found = scan("Trip")
        #expect(found.unreadable == ["private", "private.mp4"] && found.folders == [["Trip"]] && paths(found) == ["Trip/a.mp4"])
    }

    /// Reading a pipe would wait forever.
    @Test func aPipeIsNotAFile() throws {
        try file("Trip/a.mp4")
        try #require(mkfifo(base.appending(path: "Trip/pipe").path, 0o600) == 0)
        let found = scan("Trip")
        #expect(found.unreadable == ["pipe"] && paths(found) == ["Trip/a.mp4"])
    }

    @Test func runsOffTheMainActor() async throws {
        let url = try file("Trip/a.mp4").deletingLastPathComponent()
        let found = await Task.detached { FolderScan.scan([url]) { _ in false } }.value
        #expect(found.folders == [["Trip"]] && found.files.count == 1)
    }
}
