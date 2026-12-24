import CloudKit
import Foundation
import Observation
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
  /// The page is read before the listing arrives, and the upload gives up before the page does.
  @Test func anUploadThatGivesUpDuringARefreshKeepsItsPieces() async throws {
    let a = await device(); a.store.uploadTries = 1; let gate = Gate(); db.onPage = { _ = await gate.wait() }; let refresh = Task { await a.refresh() }; try await wait { gate.count == 1 }
    db.loseReply = true; await a.add([try src("x.txt", "hello world")], to: ""); #expect(a.message?.hasPrefix("Not added") == true && db.count("Items") == 1 && pending == 1)
    db.onPage = nil; gate.release(); await refresh.value; #expect(db.count("Pieces") == 3); await a.refresh(); #expect(pending == 0); await a.show(try get(a, "x.txt")); #expect(try String(contentsOf: #require(a.preview), encoding: .utf8) == "hello world")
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
  /// Stops the test if the read still waits after 10 seconds. A fault can start one more download, which nothing lets go.
  func ended(_ read: Task<Data?, Never>) async throws -> Data? { var ended = false, data: Data?; Task { data = await read.value; ended = true }; try await wait { ended }; try #require(ended, "the read still waits"); return data }
  /// Waits for `cacheBytes`, because a piece is on disk a moment before the store counts it.
  /// Piece 0 is asked for twice, with `interruption` in between. The older download ends while the newer one still runs.
  func replaced(_ olderWorks: Bool, _ interruption: (VaultModel) async -> Void) async throws {
    let a = await device(); let v = try await long(a, pieces: 3); let gate = Gate(); let data = Data("abcd".utf8)
    db.onRead = { if $0.hasSuffix(".0"), await !gate.wait() { throw CKError(.networkFailure) } }
    let older = Task { try? await a.store.piece(0, of: v) }; try await wait { gate.count == 1 && a.store.cacheBytes == 2 * v.pieceSize }; await interruption(a); #expect(a.store.loadedEnd(of: v) == 0)
    let newer = Task { try? await a.store.piece(0, of: v) }; try await wait { gate.count == 2 && a.store.cacheBytes == 2 * v.pieceSize }; #expect(gate.count == 2)
    gate.release(olderWorks); try await settle(); #expect(cached().count == 2 && a.store.loadedEnd(of: v) == 0 && gate.count == 1, "the older download changes nothing")
    gate.release(); #expect(try await ended(newer) == data); #expect(cached().count == 3 && a.store.loadedEnd(of: v) == v.size); _ = try await ended(older)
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
    #expect(a.position(of: v) == 200 && db.count("Pieces") == 10 && top(a) == ["v.mp4"]); db.asked = []; #expect(try await a.store.piece(0, of: v) == Data("abcd".utf8)); #expect(db.asked.contains("\(v.id).0"), "no decrypted copy stays")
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
    let a = await device(); let v = try await long(a, pieces: 60); a.store.retryDelay = .milliseconds(1); db.failReads = ["\(v.id).0"]; let gate = Gate(); db.onRead = { [db] in if $0.hasSuffix(".0") { db.failReads.insert($0) } else { _ = await gate.wait() } }
    await #expect(throws: VaultError.self) { try await a.store.download(v, to: self.dir.appending(path: "copy")) }; let asked = db.asked.count; db.onRead = nil; while gate.count > 0 { gate.release() }; try await settle(); #expect(asked <= 9 && db.asked.count == asked)
  }

  /// Interrupts reads at any point, also while a file is being written, and then compares the count, the space and the files.
  @Test func interruptionsAtAnyPointLeaveTheCacheInOrder() async throws {
    let a = await device(); let v = try await long(a, pieces: 40); a.store.retryDelay = .milliseconds(1)
    for round in 0..<300 {
      if round % 3 == 0 { db.failReads = ["\(v.id).\(round % 40)"] }
      let reads = [round % 40, (round * 7) % 40].map { i in Task { if let data = try? await a.store.piece(i, of: v) { #expect(data == Data("abcd".utf8)) } } }
      try await Task.sleep(for: .microseconds(round * 37 % 1500)); if round % 2 == 0 { a.clearCache() } else { a.lock(); await a.unlock(pin: "123456") }
      if round % 5 == 0 { for read in reads { await read.value } }
    }
    db.failReads = []; for i in 0..<40 { #expect(try await a.store.piece(i, of: v) == Data("abcd".utf8)) }; try await wait { !a.isLoadingAhead }; try await settle()
    #expect(cached().count == a.store.piecesKept && a.cacheBytes == Int64(cached().count) * 4); a.clearCache(); try await settle(); #expect(cached().isEmpty && a.cacheBytes == 0)
  }

  // MARK: Size, space and network

  func store(kept: Int, ahead: Int, _ n: String = "a") async -> VaultModel { let m = VaultModel(store: CloudStore(database: db, folder: dir.appending(path: "cache/\(n)"), pieceSize: 4, kept: kept, ahead: ahead), folder: dir.appending(path: n)); await m.setPIN("123456"); return m }

  @Test func theDefaultCacheHolds2560PiecesWith2304Ahead() async throws {
    let a = await device(); let v = try await long(a, pieces: 2700); let b = VaultModel(store: CloudStore(database: db, folder: dir.appending(path: "cache/b"), pieceSize: 4), folder: dir.appending(path: "b")); await b.unlock(pin: "123456")
    b.store.freeSpace = { .max }; _ = try await b.store.piece(0, of: v); try await wait { !b.store.isLoadingAhead }; #expect(loaded(b, v, through: 2304) && !loaded(b, v, through: 2305) && b.store.piecesKept == 2305)
    for i in stride(from: 5, to: 400, by: 5) { _ = try await b.store.piece(i, of: v); #expect(b.store.piecesKept <= 2560) }; try await wait { b.store.loadedEnd(of: v) == v.size }
    #expect(b.store.piecesKept == 2560 && db.asked.count == 2700); db.asked = []; _ = try await b.store.piece(395, of: v); _ = try await b.store.piece(0, of: v); #expect(db.asked.contains("\(v.id).0") && !db.asked.contains("\(v.id).395"), "the oldest went first")
  }
  @Test func aMeteredConnectionStopsAt224PiecesUntilWiFiReturns() async throws {
    let a = await store(kept: 300, ahead: 256); let v = try await long(a, pieces: 290); a.store.isMetered = true; _ = try await a.store.piece(0, of: v); try await wait { loaded(a, v, through: 224) }; try await settle()
    #expect(a.store.piecesKept == 225 && !a.isLoadingAhead); a.store.isMetered = false; #expect(a.isLoadingAhead); try await wait { loaded(a, v, through: 256) }; try await settle(); #expect(a.store.piecesKept == 257)
  }
  /// `room` is what the cache may use before the device has less than 5 GB left.
  @Test func lowSpaceEvictsThenStopsAndContinuesWhenSpaceIsBack() async throws {
    let a = await device(); let old = try await long(a, pieces: 10); await a.add([try src("w.mp4", String(repeating: "abcd", count: 30))], to: ""); let v = try get(a, "w.mp4"); a.store.retryDelay = .milliseconds(50)
    var room: Int64 = 48, checks = 0; a.store.spaceAge = .zero; a.store.freeSpace = { checks += 1; return 5 << 30 + room - a.store.cacheBytes }
    for i in 0..<10 { _ = try await a.store.piece(i, of: old) }; #expect(a.store.piecesKept == 10); _ = try await a.store.piece(0, of: v); try await wait { a.store.loadedEnd(of: v) >= 48 && !a.isLoadingAhead }
    try await settle(); let held = a.store.piecesKept; #expect((12...16).contains(held), "\(held) pieces, and at most the 4 that were on their way go over"); #expect(a.store.loadedEnd(of: v) == Int64(held) * 4, "all of the other video went first")
    checks = 0; try await settle(); #expect(checks <= 4 && a.store.piecesKept == held && !a.isLoadingAhead, "it waits between checks")
    room = 0; for i in 0..<30 { #expect(try await a.store.piece(i, of: v) == Data("abcd".utf8)) }; #expect(a.store.piecesKept <= 5, "only what is about to play or still on its way")
    _ = try await a.store.piece(0, of: v); try await settle(); #expect(a.store.loadedEnd(of: v) < v.size); room = 1 << 20; try await wait { a.store.loadedEnd(of: v) == v.size }; #expect(a.store.loadedEnd(of: v) == v.size, "nothing asked for a piece")
    a.store.stopReadingAhead(); room = 0; checks = 0; try await settle(); #expect(checks == 0, "a closed video checks nothing")
  }
  /// Reading the free space takes a while on the main thread. The space is right for what the cache held at the reading.
  @Test func oneReadingOfTheSpaceServesManyPieces() async throws {
    let a = await device(); let v = try await long(a, pieces: 30); var checks = 0, free: Int64 = 5 << 30 + 40; a.store.retryDelay = .milliseconds(50); a.store.freeSpace = { checks += 1; return free }
    _ = try await a.store.piece(0, of: v); try await wait { a.store.piecesKept >= 10 }; try await settle(); #expect((11...15).contains(a.store.piecesKept), "what the pieces took since then counts"); #expect(checks == 1)
    a.store.clearCache(); _ = try await a.store.piece(20, of: v); try await wait { a.store.loadedEnd(of: v) == v.size }; #expect(a.store.loadedEnd(of: v) == v.size, "what was deleted since then counts too"); #expect(checks == 1)
    a.store.spaceAge = .milliseconds(20); free = 1 << 40; _ = try await a.store.piece(0, of: v); try await wait { a.store.loadedEnd(of: v) == v.size }; #expect(checks > 1 && a.store.loadedEnd(of: v) == v.size)
  }
  @Test(arguments: [(5 << 30, 10), (5 << 30 - 1, 1)] as [(Int64, Int64)]) func exactlyFiveGigabytesFreeIsEnough(free: Int64, pieces: Int64) async throws {
    let a = await device(); let v = try await long(a, pieces: 10); a.store.spaceAge = .zero; a.store.freeSpace = { free }
    _ = try await a.store.piece(0, of: v); try await wait { a.store.loadedEnd(of: v) == pieces * 4 }; try await settle(); #expect(a.store.loadedEnd(of: v) == pieces * 4)
  }

  // MARK: Model

  /// What a screen sees, through observation alone.
  @Test func theModelFollowsTheCache() async throws {
    let a = await device(); let v = try await long(a, pieces: 20); var changes = 0
    func watch() { withObservationTracking { _ = (a.cacheBytes, a.isLoadingAhead) } onChange: { MainActor.assumeIsolated { changes += 1 } } }
    #expect(a.cacheBytes == 0 && !a.isLoadingAhead); watch(); _ = try await a.store.piece(0, of: v); #expect(changes == 1 && a.isLoadingAhead && a.cacheBytes > 0)
    try await wait { !a.isLoadingAhead }; #expect(a.cacheBytes == v.size && !a.isLoadingAhead); a.lock(); #expect(a.cacheBytes == v.size); watch(); a.clearCache(); #expect(changes == 2 && a.cacheBytes == 0)
    await a.unlock(pin: "123456"); db.delay = .milliseconds(20); let t = Task { try? await a.store.piece(0, of: v) }; try await wait { a.isLoadingAhead }; a.lock(); #expect(!a.isLoadingAhead); _ = await t.value
  }
  @Test func playingHoldsUntilItStopsOrTheVaultLocks() async throws {
    let a = await device(); #expect(!a.isPlaying && a.lastPlayed == nil); a.playing(false); #expect(a.lastPlayed == nil, "nothing has played")
    a.playing(true); #expect(a.isPlaying); let before = Date.now; a.playing(false); let stopped = try #require(a.lastPlayed); #expect(!a.isPlaying && stopped >= before); a.playing(false); #expect(a.lastPlayed == stopped, "closing a paused video isn't playback")
    a.playing(true); a.lock(); #expect(!a.isPlaying); a.playing(true); #expect(!a.isPlaying, "a late call from the player"); await a.unlock(pin: "123456"); #expect(!a.isPlaying)
  }
  @Test func aLockClearsTheActivityAndOldWorkLeavesTheNextOneAlone() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let x = try get(a, "x.txt"); let gate = Gate(); db.onRead = { _ in _ = await gate.wait() }
    let old = Task { await a.show(x) }; try await wait { a.activity?.contains("x.txt") == true && gate.count > 0 }; a.lock(); #expect(a.activity == nil); await a.unlock(pin: "123456")
    db.onSave = { _ in _ = await gate.wait() }; let held = gate.count; let new = Task { await a.addFolder(named: "d", in: "") }; try await wait { gate.count == held + 1 }; for _ in 0..<held { gate.release() }
    await old.value; #expect(a.activity == "Creating folder…"); gate.release(); await new.value; #expect(a.activity == nil && a.preview == nil && top(a) == ["d", "x.txt"])
  }
}
