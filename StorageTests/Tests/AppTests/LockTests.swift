import CloudKit
import Foundation
import Testing
@testable import App

/// What slow work may still do after a lock, and what it may not do when the vault stays open.
extension T {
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
    db.onPage = { _ = await gate.wait() }; let old = Task { await a.unlock(pin: "123456") }; try await wait { gate.count == 1 }
    db.onPage = { db.failNext = .changeTokenExpired; db.onPage = { _ = await gate.wait() } }; let new = Task { try await a.store.refresh() }; try await wait { gate.count == 2 }
    gate.release(); try await settle(); #expect(a.store.tree.items.isEmpty, "the new list hasn't arrived yet"); db.onPage = nil; while gate.count > 0 { gate.release() }; await old.value; try await new.value; #expect(a.store.tree.items.count == 3)
  }
}
