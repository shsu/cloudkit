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
}
