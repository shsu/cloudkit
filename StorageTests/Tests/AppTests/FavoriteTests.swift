import CloudKit
import Foundation
import Testing
@testable import App

extension T {
  @Test func favoritesReachTheOtherDevice() async throws {
    let a = await device(); await a.add([try src("x.txt", "1"), try src("y.txt", "2")], to: ""); a.message = nil; await a.toggleFavorite(try get(a, "y.txt")); await a.toggleFavorite(try get(a, "x.txt"))
    #expect(a.tree.favorites.map(\.name) == ["x.txt", "y.txt"] && a.message == nil); let b = await device("b"); #expect(b.tree.favorites.map(\.name) == ["x.txt", "y.txt"])
    await b.toggleFavorite(try get(b, "x.txt")); await a.refresh(); #expect(a.tree.favorites.map(\.name) == ["y.txt"]); #expect(!a.isFavorite(try get(a, "x.txt")))
    let y = try get(a, "y.txt"); await a.rename(y, to: "z.txt"); await a.moveToTrash(y); #expect(a.tree.favorites.isEmpty); await a.restore(y); #expect(a.tree.favorites.map(\.name) == ["z.txt"]); a.lock(); #expect(a.tree.favorites.isEmpty)
  }
  /// The heart changes at once, and changes back if iCloud can't save it.
  @Test func theHeartDoesNotWaitForICloud() async throws {
    let a = await device(); await a.add([try src("x.txt", "1")], to: ""); let x = try get(a, "x.txt"); let gate = hold(listings: true); let tap = Task { await a.toggleFavorite(x) }; try await wait { gate.count == 1 }
    #expect(a.isFavorite(x) && a.activity == nil); await a.toggleFavorite(x); #expect(gate.count == 1, "one save at a time"); letGo(gate); await tap.value; #expect(a.isFavorite(x))
    db.failSaves = [CKError(.networkFailure)]; await a.toggleFavorite(x); #expect(a.isFavorite(x) && a.message != nil)
  }
  @Test func aLockDuringTheSaveShowsNothing() async throws {
    let a = await device(); await a.add([try src("x.txt", "1")], to: ""); let x = try get(a, "x.txt"); let gate = hold(listings: true); let tap = Task { await a.toggleFavorite(x) }; try await wait { gate.count == 1 }
    a.lock(); #expect(!a.isFavorite(x)); letGo(gate); await tap.value; #expect(a.tree.items.isEmpty && a.message == nil); await a.unlock(); #expect(a.isFavorite(try get(a, "x.txt")))
  }
}
