import CloudKit
import Foundation
import Testing
@testable import App

/// A file that is added again after its upload failed. `bigFile` has 10 pieces, which go up as 0...3, 4...7 and 8...9.
extension T {
  /// The upload of `bigFile` fails for good after its first 8 pieces.
  func halfUploaded(_ a: VaultModel) async throws -> URL {
    a.store.uploadTries = 1; db.failSaving = ".8"; let x = try bigFile(); await a.add([x], to: ""); #expect(db.count("Pieces") == 8 && db.count("Items") == 0 && a.tree.items.isEmpty); db.sent = []; return x
  }
  func sentPieces() -> [String] { db.sent.filter { $0.contains(".") }.map { String($0.split(separator: ".").last ?? "") } }

  @Test(arguments: [false, true]) func aFailedUploadCarriesOn(afterARestart: Bool) async throws {
    var a = await device(); let x = try await halfUploaded(a); #expect(a.message?.contains("Add it again within 7 days") == true, "\(a.message ?? "")")
    if afterARestart { a = await device() }; await a.refresh(); #expect(db.count("Pieces") == 8, "the cleanup leaves them")
    await a.add([x], to: ""); #expect(sentPieces() == ["8", "9"]); #expect(top(a) == ["x.txt"] && pending == 0 && db.count("Pieces") == 10)
    #expect(try await content(a, try get(a, "x.txt")) == String(contentsOf: x, encoding: .utf8)); await a.add([x], to: ""); #expect(top(a) == ["x 2.txt", "x.txt"] && db.count("Pieces") == 20, "a finished upload isn't one to resume")
  }
  /// The name and the folder may differ. Only the content counts.
  @Test func aRenamedFileCarriesOn() async throws {
    let a = await device(); let x = try await halfUploaded(a); await a.addFolder(named: "d", in: ""); let y = x.deletingLastPathComponent().appending(path: "y.txt"); try FileManager.default.moveItem(at: x, to: y)
    await a.add([y], to: try get(a, "d").id); #expect(sentPieces() == ["8", "9"]); #expect(try await content(a, try get(a, "y.txt")).count == 40)
  }
  /// The same size, and different content in the first piece or in the last one that arrived.
  @Test(arguments: [0, 30]) func aChangedFileStartsFromTheBeginning(at offset: UInt64) async throws {
    let a = await device(); let x = try await halfUploaded(a); let h = try FileHandle(forWritingTo: x); try h.seek(toOffset: offset); try h.write(contentsOf: Data("#".utf8)); try h.close(); let new = try String(contentsOf: x, encoding: .utf8)
    await a.add([x], to: ""); #expect(sentPieces().count == 10); #expect(try await content(a, try get(a, "x.txt")) == new); #expect(pending == 1, "the old one waits for its own file")
  }
  /// Another device can delete the file forever, if its listing arrived without a reply.
  @Test func missingPiecesMeanANewStart() async throws {
    let a = await device(); let x = try await halfUploaded(a); db.removePiece(ending: ".2"); await a.add([x], to: ""); #expect(sentPieces().count == 10); #expect(try await content(a, try get(a, "x.txt")).count == 40)
  }
  /// A request that seemed lost can arrive late, with pieces from before the file changed.
  @Test func aLatePieceOfAnOlderVersionIsNotListed() async throws {
    let a = await device(); let x = try await halfUploaded(a); let db = db; db.onSave = { if $0.hasSuffix(".8") { db.onSave = nil; db.putPiece(like: $0, "old!") } }
    await a.add([x], to: ""); #expect(db.count("Items") == 0 && a.tree.items.isEmpty && a.message?.hasPrefix("Not added") == true); await a.add([x], to: ""); #expect(try await content(a, try get(a, "x.txt")) == String(contentsOf: x, encoding: .utf8))
  }
  @Test func unfinishedPiecesGoAwayInTheEnd() async throws {
    let a = await device(); let x = try await halfUploaded(a); a.store.keepsUnfinished = 0; await a.refresh(); #expect(db.count("Pieces") == 0 && pending == 0)
    a.store.keepsUnfinished = 60; await a.add([x], to: ""); #expect(sentPieces().count == 10 && top(a) == ["x.txt"])
  }
  @Test func aCancelLeavesNothingToResume() async throws {
    let a = await device(); let x = try await halfUploaded(a); let gate = hold(pieces: true); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }; a.imports.cancel(); letGo(gate); await add.value
    await a.refresh(); #expect(db.count("Pieces") == 0 && pending == 0 && top(a).isEmpty)
  }
  /// The listing arrived, and its reply and the app were lost. The refresh lists the file.
  @Test func aListedFileIsNotOneToResume() async throws {
    let a = await device(); a.store.uploadTries = 1; db.loseReply = true; let x = try bigFile(); await a.add([x], to: ""); await a.refresh(); #expect(top(a) == ["x.txt"] && pending == 0); await a.add([x], to: ""); #expect(top(a) == ["x 2.txt", "x.txt"] && db.count("Pieces") == 20)
  }
  /// The cleanup picked its uploads before this one carried on.
  @Test func theCleanupLeavesAnUploadThatCarriesOn() async throws {
    let a = await device(); let x = try await halfUploaded(a); let page = Gate(); let save = hold(pieces: true); db.onPage = { _ = await page.wait() }; let refresh = Task { await a.refresh() }; try await wait { page.count == 1 }; db.onPage = nil
    let add = Task { await a.add([x], to: "") }; try await wait { save.count == 1 }; a.store.keepsUnfinished = 0; page.release(); await refresh.value; #expect(db.count("Pieces") == 8); letGo(save); await add.value; #expect(try await content(a, try get(a, "x.txt")).count == 40)
  }
  /// Both devices share the defaults of this process. A real second device has its own.
  func defaults() -> [String: Any?] { ["pendingUploads": UserDefaults.standard.object(forKey: "pendingUploads"), "unfinishedUploads": UserDefaults.standard.object(forKey: "unfinishedUploads")] }
  func restore(_ d: [String: Any?]) { for (k, v) in d { UserDefaults.standard.set(v, forKey: k) } }
  /// The cleanup is busy deleting other dead uploads. Meanwhile the unfinished one is added again and finishes.
  @Test func aLongCleanupLeavesAnUploadThatFinished() async throws {
    let a = await device(); let x = try await halfUploaded(a)
    var p = UserDefaults.standard.dictionary(forKey: "pendingUploads") as! [String: Int]; for n in 0..<200 { p["dead\(n)"] = 1 }; UserDefaults.standard.set(p, forKey: "pendingUploads")
    let gate = Gate(); db.onDelete = { _ = await gate.wait() }; let refresh = Task { await a.refresh() }; try await wait { gate.count == 1 }
    await a.add([x], to: ""); #expect(top(a) == ["x.txt"] && db.count("Pieces") == 10, "it finished")
    gate.release(); await refresh.value; #expect(db.count("Items") == 1); #expect(db.count("Pieces") == 10, "listed file lost its pieces: \(db.count("Pieces"))")
  }
  /// Only one upload. The page was read before the listing, which arrives without a confirmation.
  @Test func anOldPageDoesNotHideAFinishedUpload() async throws {
    let a = await device(); let x = try await halfUploaded(a); a.store.uploadTries = 2; a.store.retryDelay = .milliseconds(1)
    let page = Gate(); db.onPage = { _ = await page.wait() }; let refresh = Task { await a.refresh() }; try await wait { page.count == 1 }; db.onPage = nil
    let db = db; db.loseReply = true; db.onRead = { if !$0.contains("."), db.count("Items") == 1 { throw CKError(.networkFailure) } }
    await a.add([x], to: ""); #expect(db.count("Items") == 1 && db.count("Pieces") == 10); db.onRead = nil
    page.release(); await refresh.value; #expect(db.count("Pieces") == 10, "listed file lost its pieces: \(db.count("Pieces"))")
  }
  /// The same, but the owner cancels while the listing is on its way.
  @Test func aCancelAfterTheListingArrivedKeepsThePieces() async throws {
    let a = await device(); let x = try await halfUploaded(a); a.store.uploadTries = 1
    let page = Gate(); db.onPage = { _ = await page.wait() }; let refresh = Task { await a.refresh() }; try await wait { page.count == 1 }; db.onPage = nil
    db.loseReply = true; let g = hold(listings: true); let add = Task { await a.add([x], to: "") }; try await wait { g.count == 1 }; a.imports.cancel(); letGo(g); await add.value
    #expect(db.count("Items") == 1 && db.count("Pieces") == 10); page.release(); await refresh.value; #expect(db.count("Pieces") == 10, "\(db.count("Pieces"))")
  }
  /// One device. The listing arrived, Delete Forever of another file listed it without a cleanup, and it went to the trash.
  @Test func aFileInTheTrashIsNotOneToResume() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); await a.moveToTrash(try get(a, "d")); let d = try #require(a.tree.trash.first)
    a.store.uploadTries = 1; db.loseReply = true; let x = try bigFile(); await a.add([x], to: ""); await a.deleteForever(d); #expect(top(a) == ["x.txt"])
    await a.moveToTrash(try get(a, "x.txt")); a.message = nil; await a.add([x], to: ""); #expect(top(a) == ["x.txt"], "message: \(a.message ?? ""), top: \(top(a)), trash: \(a.tree.trash.map(\.name))")
  }
  /// Two devices, plain. B trashed the file whose confirmation A lost.
  @Test func aFileTrashedElsewhereIsNotOneToResume() async throws {
    let a = await device(); a.store.uploadTries = 1; db.loseReply = true; let x = try bigFile(); await a.add([x], to: ""); let mine = defaults(); let b = await device("b"); restore(mine); await b.moveToTrash(try get(b, "x.txt")); a.message = nil
    await a.add([x], to: ""); #expect(top(a) == ["x.txt"], "message: \(a.message ?? ""), top: \(top(a)), trash: \(a.tree.trash.map(\.name))")
  }
  /// B deletes the listed file forever between A's check and A's listing.
  @Test func aFileDeletedForeverElsewhereIsNeverListedEmpty() async throws {
    let a = await device(); a.store.uploadTries = 1; db.loseReply = true; let x = try bigFile(); await a.add([x], to: ""); let mine = defaults(); let b = await device("b"); restore(mine); let bx = try get(b, "x.txt"); await b.moveToTrash(bx)
    let g = hold(listings: true); let add = Task { await a.add([x], to: "") }; try await wait { g.count == 1 }; db.onSave = nil; await b.deleteForever(bx); letGo(g); await add.value
    #expect(db.count("Items") == 0 || db.count("Pieces") == 10, "items \(db.count("Items")) pieces \(db.count("Pieces")) \(a.message ?? "")")
  }
  /// A cancel while the app compares the file with the pieces.
  @Test func aCancelDuringTheCheckGivesItUp() async throws {
    let a = await device(); let x = try await halfUploaded(a); db.delay = .milliseconds(100); let add = Task { await a.add([x], to: "") }; try await Task.sleep(for: .milliseconds(50)); a.imports.cancel(); await add.value; db.delay = .zero
    await a.refresh(); #expect(db.count("Pieces") == 0, "\(db.count("Pieces")) \(a.message ?? "")")
  }
  /// Added again to another folder under another name, though the first listing arrived.
  @Test func aFileListedElsewhereGetsItsOwnListing() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); a.store.uploadTries = 1; db.loseReply = true; let x = try bigFile(); await a.add([x], to: ""); a.message = nil
    let y = x.deletingLastPathComponent().appending(path: "y.txt"); try FileManager.default.moveItem(at: x, to: y); let d = try get(a, "d").id; await a.add([y], to: d); #expect(a.tree.children(of: d).map(\.name) == ["y.txt"], "\(a.message ?? "") top \(top(a))")
  }
  /// iCloud is full. Hundreds of such files must not leave a trace that every later refresh has to read.
  @Test func aFileOfWhichNothingArrivedLeavesNothing() async throws {
    let a = await device(); db.failSaves = [CKError(.quotaExceeded)]; await a.add([try bigFile()], to: ""); #expect(a.message?.contains("Add it again within") == false && pending == 1)
    await a.refresh(); #expect(pending == 0); #expect(String(decoding: UserDefaults.standard.data(forKey: "unfinishedUploads") ?? Data(), as: UTF8.self) == "{}")
  }
  /// x arrived without a reply. B moves it into a folder at the moment when A deletes that folder forever. A then adds another file of the same size.
  @Test func addingAFileDeletesNoOther() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let x = try bigFile(); a.store.uploadTries = 1; db.loseReply = true; await a.add([x], to: ""); let mine = defaults()
    let b = await device("b"); restore(mine); let bx = try get(b, "x.txt"), d = try get(b, "d")
    let g = Gate(); db.onSave = { if $0 == bx.id { _ = await g.wait() } }; let move = Task { await b.move([bx.id], to: d.id) }; try await wait { g.count == 1 }
    await a.moveToTrash(try get(a, "d")); let ad = try #require(a.tree.trash.first); await a.deleteForever(ad); db.onSave = nil; g.release(); await move.value
    await b.refresh(); #expect(top(b) == ["x.txt"], "B still has it: \(b.message ?? "")"); restore(mine)
    await a.add([try src("y.txt", String(repeating: "ABCDEFGHIJ", count: 4))], to: ""); await b.refresh(); #expect(top(b).contains("x.txt"), "x is gone: \(top(b))")
  }
}
