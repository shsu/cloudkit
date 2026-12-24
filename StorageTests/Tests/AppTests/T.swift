import CloudKit
import Foundation
import Testing
@testable import App

@Suite(.serialized) final class T {
  let db = CKDatabase(); let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  init() { DeviceAuth.ok = true; DeviceAuth.error = nil; DeviceAuth.onAsk = nil; UserDefaults.standard.removeObject(forKey: "pendingUploads"); UserDefaults.standard.removeObject(forKey: "unfinishedUploads"); UserDefaults.standard.removeObject(forKey: "positions") }
  func src(_ n: String, _ t: String) throws -> URL { let d = dir.appending(path: "src"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); let u = d.appending(path: n); try Data(t.utf8).write(to: u); return u }
  func device(_ n: String = "a") async -> VaultModel { let m = VaultModel(store: CloudStore(database: db, folder: dir.appending(path: "cache/\(n)"), pieceSize: 4, kept: 64, ahead: 32), folder: dir.appending(path: n)); await m.unlock(); return m }
  func files(_ n: String = "a") -> [String] { (FileManager.default.enumerator(atPath: dir.appending(path: n).path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".txt") } }
  func top(_ m: VaultModel) -> [String] { m.tree.children(of: Tree.root).map(\.name) }
  func get(_ m: VaultModel, _ n: String) throws -> Item { try #require(m.tree.items.values.first { $0.name == n }) }

  @Test func addSyncOpenLock() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello"), try src("y.txt", ""), try src("z.txt", "z")], to: Tree.root)
    #expect(top(a) == ["x.txt", "y.txt", "z.txt"]); #expect(files().isEmpty)
    let b = await device("b"); #expect(top(b) == ["x.txt", "y.txt", "z.txt"])  // 3 items over pages of 2
    await b.show(try get(b, "x.txt")); let p = try #require(b.preview); #expect(try String(contentsOf: p, encoding: .utf8) == "hello")
    #expect(db.staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    b.lock(); #expect(b.preview == nil && b.tree.items.isEmpty && files("b").isEmpty)
    await b.show(Item(id: "x", name: "x", parent: "", isFolder: false, size: 1, pieceSize: 4, added: .now, trashed: nil)); #expect(b.preview == nil)
    await b.unlock(); #expect(top(b).count == 3)
  }
  @Test func lockDuringDownloadLeavesNothing() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let i = try get(a, "x.txt")
    db.delay = .milliseconds(150); let t = Task { await a.show(i) }; try await Task.sleep(for: .milliseconds(40)); a.lock(); await t.value
    #expect(a.preview == nil && a.message == nil && files().isEmpty && a.tree.items.isEmpty); #expect(db.staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  }
  @Test func lockDuringRefreshAndUpload() async throws {
    let a = await device(); await a.add([try src("x.txt", "1")], to: "")
    db.delay = .milliseconds(100); let r = Task { await a.refresh() }; let s = try src("y.txt", "2"); let u = Task { await a.add([s], to: "") }
    try await Task.sleep(for: .milliseconds(30)); a.lock(); await r.value; await u.value
    #expect(a.tree.items.isEmpty && a.phase == .locked); db.delay = .zero; await a.unlock(); #expect(top(a) == ["x.txt", "y.txt"]); #expect(files().isEmpty)
  }
  @Test func staleRenameIsRefusedThenWorks() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let b = await device("b")
    await a.rename(try get(a, "x.txt"), to: "a.txt"); await b.rename(try get(b, "x.txt"), to: "b.txt")
    #expect(b.message != nil); #expect(top(b) == ["a.txt"]); await b.rename(try get(b, "a.txt"), to: "b.txt"); #expect(top(b) == ["b.txt"])
    await b.show(try get(b, "b.txt")); #expect(try String(contentsOf: #require(b.preview), encoding: .utf8) == "hello")
  }
  @Test func trashRestoreDeleteForever() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.add([try src("x.txt", "1")], to: d.id)
    await a.moveToTrash(d); #expect(top(a).isEmpty && a.tree.trash.count == 1); await a.restore(d); #expect(top(a) == ["d"] && a.tree.children(of: d.id).count == 1)
    let b = await device("b"); await a.moveToTrash(d); await a.deleteForever(d); #expect(a.tree.items.isEmpty); await b.refresh(); #expect(b.tree.items.isEmpty)
    await b.addFolder(named: "e", in: ""); await b.moveToTrash(try get(b, "e")); await a.refresh(); let e = try get(a, "e"); await a.deleteForever(e); await b.deleteForever(e); #expect(b.message == nil && b.tree.items.isEmpty)
  }
  @Test func cutDownloadIsNotShownOrExported() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); db.cut = true
    await a.show(try get(a, "x.txt")); #expect(a.preview == nil && a.message?.contains("completely") == true && files().isEmpty)
    let out = dir.appending(path: "out"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true); a.message = nil
    await a.export([try get(a, "x.txt").id], to: out); #expect(a.message?.hasPrefix("Not exported") == true)
  }
  @Test func exportWritesTree() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); await a.add([try src("x.txt", "hello")], to: try get(a, "d").id)
    let out = dir.appending(path: "out"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    await a.export([try get(a, "d").id], to: out); let root = try #require(try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first)
    #expect(try String(contentsOf: root.appending(path: "d/x.txt"), encoding: .utf8) == "hello"); #expect(a.message?.hasPrefix("Exported 2") == true)
  }
  @Test func failuresAreReported() async throws {
    let a = await device(); db.failNext = .quotaExceeded; await a.add([try src("x.txt", "1"), try src("y.txt", "1")], to: "")
    #expect(a.message?.contains("x.txt: Your iCloud storage is full") == true); #expect(top(a) == ["y.txt"])
    db.failNext = .changeTokenExpired; a.message = nil; await a.refresh(); #expect(top(a) == ["y.txt"] && a.message == nil)
  }
  @Test func onlyTheDeviceOwnerOpensIt() async throws {
    let a = await device(); await a.add([try src("x.txt", "1")], to: ""); a.lock(); DeviceAuth.ok = false; await a.unlock(); #expect(a.phase == .locked && a.message == nil && a.tree.items.isEmpty, "a cancel says nothing")
    DeviceAuth.error = CocoaError(.featureUnsupported); await a.unlock(); #expect(a.phase == .locked && a.message != nil); DeviceAuth.error = nil; DeviceAuth.ok = true; await a.unlock(); #expect(top(a) == ["x.txt"])
  }
  /// The window closes or the phone app goes to the background while the system still asks.
  @Test func aLockDuringTheQuestionKeepsItLocked() async throws {
    let a = await device(); a.lock(); let gate = Gate(); DeviceAuth.onAsk = { _ = await gate.wait() }; let unlock = Task { await a.unlock() }; try await wait { gate.count == 1 }; await a.unlock(); #expect(gate.count == 1, "one question at a time")
    a.lock(); gate.release(); await unlock.value; #expect(a.phase == .locked); DeviceAuth.onAsk = nil; await a.unlock(); #expect(a.phase == .unlocked)
  }

  @Test func lockStopsPlaybackItself() async throws {
    let a = await device(); var stops = 0; a.stopPlayback = { stops += 1 }; a.lock(); #expect(stops == 1); a.lock(); #expect(stops == 1)
    await a.unlock(); a.lock(); #expect(stops == 1)
  }
  func long(_ m: VaultModel, pieces: Int) async throws -> Item { await m.add([try src("v.mp4", String(repeating: "abcd", count: pieces))], to: ""); return try get(m, "v.mp4") }
  func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }
  /// Gives up after 10 seconds, and then the test's own check fails.
  func wait(until done: () -> Bool) async throws { let end = ContinuousClock.now + .seconds(10); while !done(), .now < end { try await Task.sleep(for: .milliseconds(5)) } }
  func loaded(_ m: VaultModel, _ v: Item, through piece: Int64) -> Bool { m.store.loadedEnd(of: v) >= min((piece + 1) * v.pieceSize, v.size) }
  @Test func readsAheadToALimitFourAtATime() async throws {
    let a = await device(); let v = try await long(a, pieces: 100); db.delay = .milliseconds(2); _ = try await a.store.piece(0, of: v); try await wait { loaded(a, v, through: 32) }; try await settle()
    #expect(Set(db.asked) == Set((0...32).map { "\(v.id).\($0)" })); #expect(db.busiest <= 5)
    db.asked = []; _ = try await a.store.piece(1, of: v); try await wait { loaded(a, v, through: 33) }; try await settle(); #expect(db.asked == ["\(v.id).33"], "each piece read lets one more load")
  }
  @Test func keepsWhatWasJustWatched() async throws {
    let a = await device(); let v = try await long(a, pieces: 100); for i in 0..<40 { _ = try await a.store.piece(i, of: v) }; try await settle()
    db.asked = []; _ = try await a.store.piece(30, of: v); #expect(!db.asked.contains("\(v.id).30"), "back 30 seconds needs no download"); #expect(a.store.piecesKept <= 64)
  }
  @Test func playingThroughNeverDownloadsTwice() async throws {
    let a = await device(); let v = try await long(a, pieces: 150); db.asked = []; db.delay = .microseconds(200)
    for i in 0..<150 { _ = try await a.store.piece(i, of: v); if i % 3 == 0 { try await Task.sleep(for: .milliseconds(3)) }; #expect(a.store.piecesKept <= 64) }
    #expect(db.asked.count == 150, "\(db.asked.count) downloads for 150 pieces")
  }
  func cached() -> [URL] { (FileManager.default.enumerator(at: dir.appending(path: "cache"), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "piece" } }
  @Test func waitingLoadsTheRestAndThenNeedsNoConnection() async throws {
    let a = await device(); let v = try await long(a, pieces: 30); _ = try await a.store.piece(0, of: v); #expect(a.store.loadedEnd(of: v) < v.size)
    try await wait { a.store.loadedEnd(of: v) == v.size }; #expect(a.store.loadedEnd(of: v) == v.size); db.asked = []
    for i in 0..<30 { #expect(try await a.store.piece(i, of: v) == Data("abcd".utf8)) }; #expect(db.asked.isEmpty)
  }
  @Test func waitingRecoversFromANetworkDrop() async throws {
    let a = await device(); let v = try await long(a, pieces: 30); a.store.retryDelay = .milliseconds(20); db.delay = .milliseconds(5)
    _ = try await a.store.piece(0, of: v); db.offline = true; try await Task.sleep(for: .milliseconds(80)); let stuck = a.store.loadedEnd(of: v); #expect(stuck < v.size)
    db.offline = false; for _ in 0..<200 where a.store.loadedEnd(of: v) < v.size { try await Task.sleep(for: .milliseconds(10)) }
    #expect(a.store.loadedEnd(of: v) == v.size)
  }
  @Test func cacheOnDiskStaysUnreadableThroughALock() async throws {
    let a = await device(); let v = try await long(a, pieces: 100); _ = try await a.store.piece(0, of: v); try await wait { loaded(a, v, through: 32) }; try await settle()
    #expect(cached().count == 33); #expect(try cached().allSatisfy { try !Data(contentsOf: $0).contains(Data("abcd".utf8)) })
    for i in 0..<100 { _ = try await a.store.piece(i, of: v); #expect(cached().count <= 65) }
    db.delay = .milliseconds(20); let t = Task { try? await a.store.piece(0, of: v) }; try await Task.sleep(for: .milliseconds(5)); a.lock(); _ = await t.value; try await settle()
    #expect(!cached().isEmpty && cached().count <= 65); #expect(try cached().allSatisfy { try !Data(contentsOf: $0).contains(Data("abcd".utf8)) })
  }
  @Test func closingOrLockingStopsReadingAhead() async throws {
    let a = await device(); let v = try await long(a, pieces: 100); db.delay = .milliseconds(10)
    _ = try await a.store.piece(0, of: v); a.store.stopReadingAhead(); try await settle(); #expect(db.asked.count <= 9)
    db.asked = []; _ = try await a.store.piece(50, of: v); a.lock(); try await settle(); #expect(db.asked.count <= 9 && a.store.piecesKept == cached().count, "a lock keeps only finished pieces")
  }
  @Test func oneFailedReadDoesNotStopPlayback() async throws {
    let a = await device(); let v = try await long(a, pieces: 10); db.failReads = ["\(v.id).0", "\(v.id).3"]
    for i in 0..<10 { #expect(try await a.store.piece(i, of: v) == Data("abcd".utf8)) }
  }
  @Test func infoReachesOtherDevicesAndSurvivesARename() async throws {
    let a = await device(); await a.add([try src("v.mp4", "abcd"), try src("x.txt", "1")], to: ""); await a.rename(try get(a, "v.mp4"), to: "w.mp4")
    let b = await device("b"); #expect(try get(b, "w.mp4").info == MediaInfo(duration: 600, width: 1920, height: 1080, video: "HEVC")); #expect(try get(b, "x.txt").info == nil)
  }
  @Test func movesSeveralAndAvoidsTakenNames() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.add([try src("x.txt", "in d")], to: d.id)
    await a.add([try src("x.txt", "top"), try src("y.txt", "y")], to: ""); let x = try #require(a.tree.children(of: "").first { $0.name == "x.txt" })
    a.message = nil; await a.move([x.id, try get(a, "y.txt").id], to: d.id); #expect(a.message == nil && top(a) == ["d"]); #expect(a.tree.children(of: d.id).map(\.name) == ["x 2.txt", "x.txt", "y.txt"])
    await a.show(try get(a, "x 2.txt")); #expect(try String(contentsOf: #require(a.preview), encoding: .utf8) == "top")
    await a.moveToTrash(Set(a.tree.children(of: d.id).map(\.id))); #expect(a.tree.children(of: d.id).isEmpty && a.tree.trash.count == 3)
  }
  /// Otherwise the file would sit in a folder that the other device may delete forever.
  @Test func neverMovesIntoAFolderTrashedElsewhere() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); await a.add([try src("x.txt", "1"), try src("y.txt", "1")], to: ""); let d = try get(a, "d"); let b = await device("b")
    await b.moveToTrash(d); await a.move([try get(a, "x.txt").id, try get(a, "y.txt").id], to: d.id); #expect(top(a) == ["x.txt", "y.txt"]); #expect(a.message?.hasPrefix("2 of 2") == true)
  }
  @Test func remembersWhereAVideoStopped() async throws {
    let a = await device(); await a.add([try src("v.mp4", "abcd")], to: ""); let v = try get(a, "v.mp4"); #expect(a.position(of: v) == nil)
    a.stopPlayback = { a.stopped(v, at: 200, duration: 600) }; a.lock(); await a.unlock(); #expect(a.position(of: v) == 200)
    a.stopped(v, at: 595, duration: 600); #expect(a.position(of: v) == nil)
  }
  @Test func lockHidesDetails() async throws {
    let a = await device(); await a.add([try src("v.mp4", "abcd")], to: ""); a.details = try get(a, "v.mp4"); a.lock(); #expect(a.details == nil)
  }
  @Test func aPreviewLoadsOnlyALittleAhead() async throws {
    let a = await device(); let v = try await long(a, pieces: 100); _ = try await a.store.piece(50, of: v, ahead: 4); try await wait { loaded(a, v, through: 54) }; try await settle()
    #expect(Set(db.asked) == Set((50...54).map { "\(v.id).\($0)" }))
    db.asked = []; _ = try await a.store.piece(0, of: v); try await wait { loaded(a, v, through: 32) }; try await settle(); #expect(db.asked.count == 33, "opening it afterwards loads fully again")
  }
  var pending: Int { (UserDefaults.standard.dictionary(forKey: "pendingUploads") ?? [:]).count }
  @Test func bigFileInPiecesRoundTrips() async throws {
    let a = await device(); let text = String((0..<103).map { Character(UnicodeScalar(65 + $0 % 26)!) }); await a.add([try src("x.txt", text)], to: "")
    #expect(db.count("Pieces") == 26 && pending == 0); await a.show(try get(a, "x.txt")); #expect(try String(contentsOf: #require(a.preview), encoding: .utf8) == text)
    let i = try get(a, "x.txt"); a.lock(); await a.unlock(); let b = await device("b"); db.asked = []; _ = try await b.store.piece(20, of: i); try await wait { loaded(b, i, through: 25) }; try await Task.sleep(for: .milliseconds(50)); #expect(Set(db.asked) == Set((20..<26).map { "\(i.id).\($0)" }), "a skip loads from there on, nothing before")
    await a.moveToTrash(i); await a.deleteForever(i); #expect(db.count("Pieces") == 0 && db.count("Items") == 0)
  }
  @Test func failedUploadIsNotListedAndIsCleanedUp() async throws {
    let a = await device(); a.store.uploadTries = 1; a.store.keepsUnfinished = 0; db.failSaving = ".5"; await a.add([try src("x.txt", String(repeating: "a", count: 40))], to: "")
    #expect(a.message?.contains("x.txt") == true && db.count("Items") == 0 && db.count("Pieces") > 0 && a.tree.items.isEmpty); await a.refresh(); #expect(db.count("Pieces") == 0 && pending == 0)
  }
  @Test func lostConfirmationKeepsTheFile() async throws {
    let a = await device(); a.store.uploadTries = 1; db.loseReply = true; await a.add([try src("x.txt", "hello world")], to: ""); #expect(a.message?.hasPrefix("Not added") == true)
    await a.refresh(); #expect(pending == 0); await a.show(try get(a, "x.txt")); #expect(try String(contentsOf: #require(a.preview), encoding: .utf8) == "hello world")
  }
  @Test func lockDuringCleanupNeverDeletesGoodFiles() async throws {
    let a = await device(); a.store.uploadTries = 1; db.loseReply = true; await a.add([try src("good.txt", "hello world")], to: "")
    let good = db.count("Pieces")
    // several abandoned uploads, so that whatever the order one is deleted before the good file is looked at
    var p = UserDefaults.standard.dictionary(forKey: "pendingUploads") as! [String: Int]; for n in 0..<20 { p["dead\(n)"] = 1 }; UserDefaults.standard.set(p, forKey: "pendingUploads")
    db.onDelete = { await a.lock() }; await a.refresh(); #expect(a.phase == .locked); #expect(db.count("Pieces") == good)
  }
  /// 40 bytes are 10 pieces, so 3 batches and the listing.
  func bigFile() throws -> URL { try src("x.txt", String(repeating: "0123456789", count: 4)) }
  func arrived(_ a: VaultModel) async throws { #expect(a.message?.hasPrefix("Added 1") == true, "\(a.message ?? "")"); #expect(db.count("Pieces") == 10 && db.count("Items") == 1 && pending == 0); await a.show(try get(a, "x.txt")); #expect(try String(contentsOf: #require(a.preview), encoding: .utf8) == String(repeating: "0123456789", count: 4)) }
  @Test func uploadContinuesAfterADroppedConnection() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(5); db.delay = .milliseconds(5); let f = try bigFile(); let t = Task { await a.add([f], to: "") }
    try await wait { db.count("Pieces") >= 4 }; db.offline = true; try await wait { a.imports.progress?.contains("Waiting for iCloud") == true }; #expect(a.imports.progress?.contains("Waiting for iCloud") == true); let before = db.names("Pieces")
    db.offline = false; await t.value; #expect(Set(before).isSubset(of: db.names("Pieces")), "it continues, and doesn't start again"); try await arrived(a)
  }
  @Test(arguments: [CKError.Code.networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy, .serverResponseLost]) func uploadSurvivesEachTemporaryError(code: CKError.Code) async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(1); db.failSaves = [CKError(code), CKError(code)]; await a.add([try bigFile()], to: ""); try await arrived(a)
  }
  @Test(arguments: [false, true]) func lostRepliesDontFailOrDuplicate(conflictsThrow: Bool) async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(1); db.conflictsThrow = conflictsThrow; db.losePieceReply = true; db.loseReply = true; await a.add([try bigFile()], to: ""); try await arrived(a)
  }
  @Test func uploadWaitsAsLongAsICloudAsks() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(1); db.failSaves = [CKError(.requestRateLimited, retryAfter: 0.3)]; await a.add([try bigFile()], to: ""); #expect(try #require(db.saveTimes.dropFirst().first) - db.saveTimes[0] >= .milliseconds(300)); try await arrived(a)
  }
  @Test func fullStorageFailsAtOnce() async throws {
    let a = await device(); db.failSaves = [CKError(.quotaExceeded)]; await a.add([try bigFile()], to: ""); #expect(db.saveTimes.count == 1 && a.message?.contains("storage is full") == true)
  }
  @Test func uploadGivesUpInTheEnd() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(1); a.store.uploadTries = 3; db.failSaves = Array(repeating: CKError(.networkFailure), count: 9); await a.add([try bigFile()], to: ""); #expect(db.saveTimes.count == 3 && a.message?.hasPrefix("Not added") == true)
  }
  @Test func uploadFinishesAfterALockWhileWaiting() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(5); db.offline = true; let f = try bigFile(); let t = Task { await a.add([f], to: "") }
    try await wait { a.imports.progress?.contains("Waiting for iCloud") == true }; a.lock(); db.offline = false; await t.value; #expect(a.tree.items.isEmpty && a.store.tree.items.isEmpty && a.message == nil); await a.unlock(); a.message = "Added 1"; try await arrived(a)
  }
  @Test func restoredElsewhereIsNotDeleted() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let x = try get(a, "x.txt"); await a.moveToTrash(x); let b = await device("b"); await b.restore(x)
    await a.deleteForever(x); #expect(a.message != nil && db.count("Pieces") == 2); #expect(top(a) == ["x.txt"])
  }
  /// The older page arrives while Delete Forever reads the list. Both began at the same change token.
  @Test func aRefreshInFlightHidesNoRestore() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let x = try get(a, "x.txt"); await a.moveToTrash(x); let b = await device("b"); let gate = Gate()
    db.onPage = { _ = await gate.wait() }; let old = Task { try await a.store.refresh() }; try await wait { gate.count == 1 }; await b.restore(x)
    let delete = Task { await a.deleteForever(x) }; try await wait { gate.count == 2 }; gate.release(); try await old.value; db.onPage = nil; gate.release(); await delete.value
    #expect(a.message?.contains("changed on another device") == true, "\(a.message ?? "")"); #expect(db.count("Pieces") == 2 && db.count("Items") == 1 && top(a) == ["x.txt"])
  }
  /// Deleting a big folder takes minutes, and the other Mac can restore it in the middle.
  @Test func aFolderRestoredWhileItIsDeletedKeepsTheRest() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.add([try src("x.txt", "1"), try src("y.txt", "2")], to: d.id); await a.moveToTrash(d); let b = await device("b")
    db.onDelete = { await b.restore(d) }; await a.deleteForever(d); #expect(a.message?.contains("changed on another device") == true, "\(a.message ?? "")")
    #expect(db.count("Pieces") == 1 && db.count("Items") == 2 && a.tree.children(of: d.id).count == 1)
  }
  /// Cleaning up a cancelled upload takes time, and the other Mac can restore the item after the list was read.
  @Test(arguments: [false, true]) func nothingComesBetweenTheListAndTheDeletion(isExpired: Bool) async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let x = try get(a, "x.txt"); await a.moveToTrash(x); let gate = hold(pieces: true); let y = try src("y.txt", "1"); let add = Task { await a.add([y], to: "") }
    try await wait { gate.count == 1 }; let unread = Gate(); db.onPage = { _ = await unread.wait() }; let old = Task { await a.refresh() }; try await wait { unread.count == 1 }; db.onPage = nil; a.imports.cancel(); letGo(gate); await add.value; unread.release(); await old.value
    #expect(pending == 1 && db.count("Pieces") == 3, "the refresh began before the cancel"); a.message = nil; if isExpired { db.failNext = .changeTokenExpired }; await a.deleteForever(x)
    #expect(pending == 1 && db.count("Pieces") == 1 && db.count("Items") == 0 && a.message == nil, "the cleanup waits for the next refresh"); await a.refresh(); #expect(pending == 0 && db.count("Pieces") == 0)
  }
  /// Another refresh starts the list over and completes it while Delete Forever still waits for its own page.
  @Test func aListThatStartedOverHidesNoRestore() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let x = try get(a, "x.txt"); await a.moveToTrash(x); await a.refresh(); let b = await device("b"); let gate = Gate()
    db.onPage = { _ = await gate.wait() }; let delete = Task { await a.deleteForever(x) }; try await wait { gate.count == 1 }; db.onPage = nil; db.failNext = .changeTokenExpired; try await a.store.refresh(); #expect(a.store.isComplete)
    await b.restore(x); gate.release(); await delete.value; #expect(a.message?.contains("changed on another device") == true, "\(a.message ?? "")"); #expect(db.count("Pieces") == 2 && db.count("Items") == 1 && top(a) == ["x.txt"])
  }
  /// Another refresh has started the list over, and only the folder and one of its files are here. The other two would end up at the top.
  @Test func anIncompleteListDeletesNothing() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.moveToTrash(d); await a.add([try src("x.txt", "1"), try src("y.txt", "1"), try src("z.txt", "1")], to: d.id); await a.refresh(); a.message = nil
    let (first, second) = (Gate(), Gate()); var pages = 0; db.onPage = { _ = await first.wait() }; let delete = Task { await a.deleteForever(d) }; try await wait { first.count == 1 }
    db.onPage = { if await MainActor.run(body: { pages += 1; return pages == 2 }) { _ = await second.wait() } }; db.failNext = .changeTokenExpired; let refresh = Task { try await a.store.refresh() }; try await wait { second.count == 1 }
    #expect(!a.store.isComplete && a.store.tree.items.count == 2 && a.store.tree.items[d.id] != nil); first.release(); await delete.value; #expect(a.message?.contains("changed on another device") == true, "\(a.message ?? "")")
    second.release(); try await refresh.value; #expect(db.count("Items") == 4 && db.count("Pieces") == 3 && a.store.tree.items.count == 4)
  }
  /// The reply to a save can be older than what a refresh found in the meantime.
  @Test func aLateReplyHidesNoRestore() async throws {
    let a = await device(); await a.add([try src("x.txt", "hello")], to: ""); let x = try get(a, "x.txt"); let b = await device("b"); let gate = Gate(); let db = db
    db.onReply = { _ in db.onReply = nil; _ = await gate.wait() }; let trash = Task { await a.moveToTrash(x) }; try await wait { gate.count == 1 }
    await b.refresh(); await b.restore(x); await a.refresh(); gate.release(); await trash.value; #expect(top(a) == ["x.txt"])
    await a.deleteForever(x); #expect(db.count("Pieces") == 2 && top(a) == ["x.txt"])
  }
  /// The other Mac deletes a new folder before the reply arrives here. An import can end in between.
  @Test(arguments: [false, true]) func aLateReplyBringsNoDeletedFolderBack(endsImport: Bool) async throws {
    let a = await device(); let b = await device("b"); let gate = Gate(); let db = db; db.onReply = { _ in db.onReply = nil; _ = await gate.wait() }; let new = Task { await a.addFolder(named: "d", in: "") }; try await wait { gate.count == 1 }
    await b.refresh(); let d = try get(b, "d"); try await a.store.refresh(); await b.moveToTrash(d); await b.deleteForever(d); try await a.store.refresh(); if endsImport { await a.add([try src("x.txt", "1")], to: "") }
    gate.release(); await new.value; #expect(top(a) == (endsImport ? ["x.txt"] : []) && a.store.tree.items.count == (endsImport ? 1 : 0), "\(top(a))")
  }
  /// Only the upper case changes, or nothing does, so the item's own name isn't taken.
  @Test func anItemsOwnNameIsFreeForIt() async throws {
    let a = await device(); for name in ["trip", "e"] { await a.addFolder(named: name, in: "") }; await a.rename(try get(a, "trip"), to: "Trip"); #expect(top(a) == ["e", "Trip"], "\(top(a))")
    await a.restore(try get(a, "Trip")); #expect(top(a) == ["e", "Trip"], "restored elsewhere already: \(top(a))"); await a.rename(try get(a, "e"), to: "TRIP"); #expect(top(a) == ["Trip", "TRIP 2"], "\(top(a))")
  }
  /// It shows at the top, and the owner moves it there.
  @Test func aFileWhoseFolderIsGoneKeepsItsNameAtTheTop() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); let b = await device("b"); await a.moveToTrash(d); let x = try src("x.txt", "1")
    db.onDelete = { await b.add([x], to: d.id) }; await a.deleteForever(d); await a.refresh(); #expect(top(a) == ["x.txt"]); await a.move([try get(a, "x.txt").id], to: ""); #expect(top(a) == ["x.txt"] && a.message == nil, "\(top(a))")
  }
  @Test func thumbnailsLoadTogetherAndVanishOnLock() async throws {
    let a = await device(); await a.add([try src("1.jpg", "1"), try src("2.jpg", "2"), try src("3.jpg", "3")], to: ""); let items = a.tree.children(of: "")
    await withTaskGroup(of: Void.self) { g in for i in items { g.addTask { await a.wantThumbnail(i) } } }
    #expect(a.thumbnails.count == 3 && db.thumbCalls == 1); await a.show(items[0]); #expect(a.viewing == items[0] && a.preview == nil && files().isEmpty); a.lock(); #expect(a.thumbnails.isEmpty && a.viewing == nil)
  }
}
