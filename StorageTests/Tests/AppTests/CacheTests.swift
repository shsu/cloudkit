import CloudKit
import Foundation
import Testing
@testable import App

/// Holds work in the stand-in until the test lets it go.
final class Gate {
  private var held: [CheckedContinuation<Bool, Never>] = []
  var count: Int { held.count }
  func wait() async -> Bool { await withCheckedContinuation { held.append($0) } }
  /// Lets the oldest one finish, or fail.
  func release(_ works: Bool = true) { if !held.isEmpty { held.removeFirst().resume(returning: works) } }
}

extension T {
  /// The refresh lists the vault, and then the upload finishes while the cleanup deletes something else.
  /// There are 200 abandoned uploads, so that one of them almost always comes first.
  @Test func anUploadThatFinishesDuringCleanupKeepsItsPieces() async throws {
    let a = await device(); let gate = Gate(); let file = try src("x.txt", "hello world")
    db.onSave = { if !$0.contains(".") { _ = await gate.wait() } }  // the listing, not the pieces
    let upload = Task { await a.add([file], to: "") }; try await wait { gate.count == 1 }
    var all = UserDefaults.standard.dictionary(forKey: "pendingUploads") ?? [:]; for n in 0..<200 { all["dead\(n)"] = 1 }; UserDefaults.standard.set(all, forKey: "pendingUploads")
    db.onDelete = { await gate.release(); await upload.value }
    try await a.store.refresh(); #expect(db.count("Pieces") == 3 && pending == 0)
    await a.refresh(); await a.show(try get(a, "x.txt")); #expect(a.message?.hasPrefix("Added") == true); #expect(try String(contentsOf: #require(a.preview), encoding: .utf8) == "hello world")
  }
  /// A refused change refreshes the list. If the vault locked in between, that would read the names again.
  @Test func aRefusedChangeAfterALockLoadsNoNames() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let b = await device("b"); await a.rename(try get(a, "x.txt"), to: "a.txt")
    let gate = Gate(); db.onSave = { _ in _ = await gate.wait() }; let x = try get(b, "x.txt"); let change = Task { await b.rename(x, to: "b.txt") }
    try await wait { gate.count == 1 }; b.lock(); gate.release(); await change.value; #expect(b.store.tree.items.isEmpty && b.tree.items.isEmpty && b.message == nil)
  }

  // MARK: Cache through a lock

  func loadedVideo(_ a: VaultModel, pieces: Int = 10) async throws -> Item { let v = try await long(a, pieces: pieces); _ = try await a.store.piece(0, of: v); try await wait { a.store.loadedEnd(of: v) == v.size }; return v }
  func relock(_ a: VaultModel) async { a.lock(); await a.unlock(pin: "123456"); db.asked = [] }

  @Test func loadedPiecesSurviveALock() async throws {
    let a = await device(); let v = try await loadedVideo(a); await relock(a); db.offline = true
    for i in 0..<10 { #expect(try await a.store.piece(i, of: v) == Data("abcd".utf8)) }; #expect(db.asked.isEmpty && a.store.loadedEnd(of: v) == v.size)
  }
  /// The decrypted copy would answer even without the file.
  @Test func aLockDropsDecryptedPiecesAndTheReadingPlace() async throws {
    let a = await device(); let v = try await loadedVideo(a); a.lock(); #expect(a.store.loadedEnd(of: v) == 0 && a.store.tree.items.isEmpty)
    await a.unlock(pin: "123456"); for file in cached() { try FileManager.default.removeItem(at: file) }; db.asked = []
    #expect(try await a.store.piece(0, of: v) == Data("abcd".utf8)); #expect(db.asked.contains("\(v.id).0"))
  }
  /// A preview can ask once more before its screen goes away.
  @Test func nothingLoadsWhileLocked() async throws {
    let a = await device(); let v = try await loadedVideo(a); a.lock(); db.asked = []
    await #expect(throws: VaultError.self) { try await a.store.piece(0, of: v) }; try await settle(); #expect(db.asked.isEmpty && a.store.loadedEnd(of: v) == 0)
  }
  @Test(arguments: [true, false]) func aDownloadFromBeforeALockLeavesTheNewOneAlone(olderWorks: Bool) async throws { try await replaced(olderWorks) { a in a.lock(); await a.unlock(pin: "123456") } }
  @Test(arguments: [true, false]) func aDownloadFromBeforeAClearLeavesTheNewOneAlone(olderWorks: Bool) async throws { try await replaced(olderWorks) { a in a.store.clearCache(); #expect(a.store.cacheBytes == 0 && self.cached().isEmpty) } }
  /// Piece 0 is asked for twice, with `interruption` in between. The older download ends while the newer one still runs.
  func replaced(_ olderWorks: Bool, _ interruption: (VaultModel) async -> Void) async throws {
    let a = await device(); let v = try await long(a, pieces: 3); let gate = Gate(); let data = Data("abcd".utf8)
    db.onRead = { if $0.hasSuffix(".0"), await !gate.wait() { throw CKError(.networkFailure) } }
    let older = Task { try? await a.store.piece(0, of: v) }; try await wait { gate.count == 1 && cached().count == 2 }; await interruption(a); #expect(a.store.loadedEnd(of: v) == 0)
    let newer = Task { try await a.store.piece(0, of: v) }; try await wait { gate.count == 2 && cached().count == 2 }; #expect(gate.count == 2)
    gate.release(olderWorks); try await settle(); #expect(cached().count == 2 && a.store.loadedEnd(of: v) == 0 && gate.count == 1, "the older download changes nothing")
    gate.release(); #expect(try await newer.value == data); #expect(cached().count == 3 && a.store.loadedEnd(of: v) == v.size); _ = await older.value
    _ = try await a.store.piece(2, of: v); _ = try await a.store.piece(1, of: v); db.onRead = nil; await relock(a); db.offline = true; #expect(try await a.store.piece(0, of: v) == data, "the file on disk is the right one"); #expect(db.asked.isEmpty)
  }
  @Test func aNewLaunchDeletesWhatTheLastOneLeft() async throws {
    let a = await device(); _ = try await loadedVideo(a); #expect(cached().count == 10)
    _ = CloudStore(database: db, folder: dir.appending(path: "cache/a")); #expect(cached().isEmpty)
  }
  @Test func aMissingZoneEmptiesTheCacheAndAnExpiredTokenDoesNot() async throws {
    let a = await device(); let v = try await loadedVideo(a); await a.refresh(); db.failNext = .changeTokenExpired; await a.refresh(); #expect(cached().count == 10 && top(a) == ["v.mp4"])
    db.asked = []; _ = try await a.store.piece(5, of: v); #expect(db.asked.isEmpty); db.failNext = .userDeletedZone; await a.refresh(); #expect(cached().isEmpty && a.store.cacheBytes == 0)
  }

  // MARK: Clear Cache

  @Test func clearCacheDeletesEveryPieceAndNothingElse() async throws {
    let a = await device(); let v = try await loadedVideo(a); a.stopped(v, at: 200, duration: 600); #expect(a.store.cacheBytes == v.size)
    a.store.clearCache(); #expect(a.store.cacheBytes == 0 && a.store.piecesKept == 0 && cached().isEmpty && a.store.loadedEnd(of: v) == 0); try await settle(); #expect(cached().isEmpty)
    #expect(a.position(of: v) == 200 && db.count("Pieces") == 10 && top(a) == ["v.mp4"]); db.asked = []; #expect(try await a.store.piece(0, of: v) == Data("abcd".utf8)); #expect(db.asked.first == "\(v.id).0", "no decrypted copy stays")
  }
  /// Clearing isn't a failed download, so it doesn't use up the one retry.
  @Test func playbackSurvivesClearingTwiceAndADrop() async throws {
    let a = await device(); let v = try await long(a, pieces: 1); let gate = Gate(); db.onRead = { _ in if await !gate.wait() { throw CKError(.networkFailure) } }
    let read = Task { try await a.store.piece(0, of: v) }; for works in [true, true] { try await wait { gate.count == 1 }; a.store.clearCache(); gate.release(works) }
    try await wait { gate.count == 1 }; gate.release(false); try await wait { gate.count == 1 }; gate.release(); #expect(try await read.value == Data("abcd".utf8))
  }
  @Test func aRefreshContinuesThroughAClear() async throws {
    let a = await device(); await a.add([try src("x.txt", "1"), try src("y.txt", "2"), try src("z.txt", "3")], to: ""); a.lock(); db.delay = .milliseconds(20)
    let open = Task { await a.unlock(pin: "123456") }; try await Task.sleep(for: .milliseconds(5)); a.store.clearCache(); await open.value; #expect(top(a).count == 3)
  }
  /// The system can empty the temporary folder of an app that runs for days.
  @Test func theCacheRecoversWhenItsFolderIsDeleted() async throws {
    let a = await device(); let v = try await loadedVideo(a); try FileManager.default.removeItem(at: dir.appending(path: "cache/a")); await relock(a)
    #expect(try await a.store.piece(7, of: v) == Data("abcd".utf8)); #expect(cached().count == 1)
  }

  // MARK: Loading ahead stops

  @Test func closingDuringARetryStopsReadingAhead() async throws {
    let a = await device(); let v = try await long(a, pieces: 500); let gate = Gate(); a.store.retryDelay = .milliseconds(1); db.delay = .milliseconds(20); db.onRead = { if $0.hasSuffix(".0"), await !gate.wait() { throw CKError(.networkFailure) } }
    let read = Task { try? await a.store.piece(0, of: v) }; try await wait { gate.count == 1 }; a.store.stopReadingAhead(); try await settle(); db.asked = []; gate.release(false); try await wait { gate.count == 1 }; gate.release(); _ = await read.value
    try await settle(); #expect(db.asked == ["\(v.id).0"])
  }
  @Test func aFailedExportStopsReadingAhead() async throws {
    let a = await device(); let v = try await long(a, pieces: 60); a.store.retryDelay = .milliseconds(1); db.failReads = ["\(v.id).0"]; db.onRead = { [db] in if $0.hasSuffix(".0") { db.failReads.insert($0) } }
    await #expect(throws: VaultError.self) { try await a.store.download(v, to: self.dir.appending(path: "copy")) }; try await settle(); let asked = db.asked.count; try await settle(); #expect(asked <= 9 && db.asked.count == asked)
  }
}
