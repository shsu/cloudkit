import Foundation
import Testing

@testable import Core

@Suite struct OpenFilesTests {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func deletesReadableCopiesWhenItGoesAway() throws {
        var files: OpenFiles? = try OpenFiles(in: base)
        let url = try #require(try files?.slot(named: "secret.txt"))
        try Data("x".utf8).write(to: url)
        files = nil
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func clearsLeftoversFromACrash() throws {
        let stale = base.appending(path: "old/secret.txt")
        try FileManager.default.createDirectory(at: stale.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: stale)
        try OpenFiles.removeLeftovers(in: base)
        #expect(!FileManager.default.fileExists(atPath: base.path))
        try OpenFiles.removeLeftovers(in: base)
    }

    @Test func sameNameTwiceGetsSeparateFiles() throws {
        let files = try OpenFiles(in: base)
        #expect(try files.slot(named: "a.txt") != files.slot(named: "a.txt"))
    }
}
