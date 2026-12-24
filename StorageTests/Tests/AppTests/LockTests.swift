import CloudKit
import Foundation
import Testing
@testable import App

/// What slow work may still do after a lock, and what it may not do when the vault stays open.
extension T {
  // MARK: Names

  @Test func anExportThatEndsAfterALockNamesNothing() async throws {
    let a = await device(); await a.add([try src("x.txt", "1"), try src("y.txt", "2")], to: ""); let ids = [try get(a, "x.txt").id, try get(a, "y.txt").id]; let gate = Gate()
    let out = dir.appending(path: "out"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true); db.onRead = { _ in _ = await gate.wait() }
    let export = Task { await a.export(ids, to: out) }; try await wait { gate.count == 1 }; gate.release(); try await wait { gate.count == 1 && a.activity == "Exporting 2 of 2…" }
    a.lock(); await a.unlock(); db.onSave = { _ in _ = await gate.wait() }; let new = Task { await a.addFolder(named: "d", in: "") }; try await wait { gate.count == 2 }
    gate.release(); await export.value; #expect(a.message == "The vault locked, so the export stopped after 1 of 2 items."); #expect(a.activity == "Creating folder…", "the next session's own line stays"); gate.release(); await new.value
  }
  /// Photos can take minutes to hand over what was picked, and the vault may lock before that.
  @Test func filesAddedWhileLockedArriveWithoutTheirNames() async throws {
    let a = await device(); a.lock(); await a.add([try src("x.txt", "hello"), dir.appending(path: "gone.txt")], to: "")
    #expect(a.message == "1 of 2 files weren’t added." && a.tree.items.isEmpty && a.store.tree.items.isEmpty); await a.unlock(); #expect(top(a) == ["x.txt"])
  }
  /// A tap starts a task, and the vault can lock before the task runs.
  @Test func aLateTapOpensNothing() async throws {
    let a = await device(); await a.add([try src("v.mp4", "abcd"), try src("p.jpg", "1")], to: ""); let (v, p) = (try get(a, "v.mp4"), try get(a, "p.jpg")); a.lock()
    await a.show(v); await a.wantThumbnail(p); #expect(a.viewing == nil && a.thumbnails.isEmpty && db.thumbCalls == 0)
  }
  /// The decrypted copy would answer even without the file.
  @Test func aPieceDecryptedDuringALockIsNotKept() async throws {
    let a = await device(); let b = VaultModel(store: CloudStore(database: db, folder: dir.appending(path: "cache/b"), pieceSize: 4 << 20, kept: 64, ahead: 32), folder: dir.appending(path: "b")); a.lock(); await b.unlock()
    await b.add([try src("v.mp4", String(repeating: "abcd", count: 1 << 20))], to: ""); let v = try get(b, "v.mp4"); _ = try await b.store.piece(0, of: v); await relock(b)
    let read = Task { try await b.store.piece(0, of: v) }; try await wait { b.store.loadedEnd(of: v) == v.size }; b.lock(); await #expect(throws: VaultError.self, "the lock came while the piece was being decrypted") { try await read.value }
    await b.unlock(); for file in cached() { try FileManager.default.removeItem(at: file) }; db.asked = []; _ = try await b.store.piece(0, of: v); #expect(db.asked == ["\(v.id).0"])
  }

  // MARK: Playback in an open vault

  @Test func playbackContinuesWhenTheListStartsOver() async throws {
    let a = await device(); let v = try await long(a, pieces: 100); await a.refresh(); _ = try await a.store.piece(0, of: v); try await wait { loaded(a, v, through: 32) }; try await settle()
    let gate = Gate(); db.onRead = { _ in _ = await gate.wait() }; let read = Task { try await a.store.piece(40, of: v) }; try await wait { gate.count == 4 }
    a.message = nil; db.failNext = .changeTokenExpired; await a.refresh(); #expect(top(a) == ["v.mp4"] && a.message == nil); #expect(a.isLoadingAhead)
    db.onRead = nil; while gate.count > 0 { gate.release() }; #expect(try await read.value == Data("abcd".utf8)); try await wait { loaded(a, v, through: 72) }; #expect(loaded(a, v, through: 72), "loading ahead continues")
  }
  @Test func aFileDeletedElsewherePlaysOnFromTheCache() async throws {
    let a = await device(); let v = try await loadedVideo(a); let b = await device("b"); await b.moveToTrash(v); await b.deleteForever(v); await a.refresh(); #expect(a.store.tree.items.isEmpty)
    #expect(try await a.store.piece(5, of: v) == Data("abcd".utf8))
  }
  /// Both pages start from the beginning, so their change tokens can't tell them apart.
  @Test func aPageFromBeforeTheListStartedOverIsIgnored() async throws {
    let a = await device(); await a.add([try src("x.txt", "1"), try src("y.txt", "2"), try src("z.txt", "3")], to: ""); a.lock(); let gate = Gate(); let db = db
    db.onPage = { _ = await gate.wait() }; let old = Task { await a.unlock() }; try await wait { gate.count == 1 }
    db.onPage = { db.failNext = .changeTokenExpired; db.onPage = { _ = await gate.wait() } }; let new = Task { try await a.store.refresh() }; try await wait { gate.count == 2 }
    gate.release(); try await settle(); #expect(a.store.tree.items.isEmpty, "the new list hasn't arrived yet"); db.onPage = nil; while gate.count > 0 { gate.release() }; await old.value; try await new.value; #expect(a.store.tree.items.count == 3)
  }

  // MARK: Unlocking

  /// The app goes to the background during the question and comes back. The first question ends after the second began.
  @Test(arguments: [false, true]) func anAnswerCountsOnlyForItsOwnQuestion(first: Bool) async throws {
    let a = await device(); a.lock(); let gate = Gate(); DeviceAuth.onAsk = { DeviceAuth.ok = await gate.wait() }
    let one = Task { await a.unlock() }; try await wait { gate.count == 1 }; a.lock(); let two = Task { await a.unlock() }; try await wait { gate.count == 2 }
    gate.release(first); await one.value; #expect(a.phase == .locked, "old answer opened it")
    gate.release(true); await two.value; #expect(a.phase == .unlocked, "the new answer was dropped")
  }

  /// Subtitles need a file to listen to. No copy may outlive its use or a lock.
  @Test func aLentCopyGoesAwayAgain() async throws {
    let a = await device(); await a.add([try src("x.m4a", "sound")], to: ""); let x = try get(a, "x.m4a"); var lent: URL?; var sound: Data?
    try await a.withCopy(of: x) { lent = $0; sound = try Data(contentsOf: $0) }; #expect(sound == Data("sound".utf8))
    let first = try #require(lent); #expect(!FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
    await #expect(throws: CancellationError.self) { try await a.withCopy(of: x) { lent = $0; throw CancellationError() } }; let second = try #require(lent); #expect(second != first && !FileManager.default.fileExists(atPath: second.path))
    try await a.withCopy(of: x) { a.lock(); #expect(!FileManager.default.fileExists(atPath: $0.path)) }
    lent = nil; try await a.withCopy(of: x) { lent = $0 }; #expect(lent == nil, "a locked vault lends nothing")
  }
}
