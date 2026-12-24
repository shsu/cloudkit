import CloudKit
import Foundation
import Testing
@testable import App

/// The import queue: folders, free names, Cancel, and what it shows around a lock.
extension T {
  // MARK: Helpers

  /// Writes files below `drop/` in the test's folder. Each file holds its own path. A path that ends in a slash is an empty folder.
  func onDisk(_ paths: String...) throws -> URL {
    let base = dir.appending(path: "drop")
    for path in paths {
      let url = base.appending(path: path); let isFolder = path.hasSuffix("/")
      try FileManager.default.createDirectory(at: isFolder ? url : url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !isFolder { try Data(path.utf8).write(to: url) }
    }
    return base
  }
  /// The paths of everything outside the trash, with equal names as they are.
  func paths(_ a: VaultModel) -> [String] { func below(_ folder: String, _ path: String) -> [String] { a.tree.children(of: folder).flatMap { [path + $0.name] + ($0.isFolder ? below($0.id, path + $0.name + "/") : []) } }; return below("", "").sorted() }
  func content(_ a: VaultModel, _ item: Item) async throws -> String { var data = Data(); for i in 0..<(try a.store.pieces(of: item).count) { data += try await a.store.piece(i, of: item) }; return String(decoding: data, as: UTF8.self) }
  /// Holds every save of a piece or of a listing until the test lets it go.
  func hold(pieces: Bool = false, listings: Bool = false) -> Gate { let gate = Gate(); db.onSave = { if $0.contains(".") ? pieces : listings { await self.wait(at: gate) } }; return gate }
  /// A save can reach this just after `letGo`.
  func wait(at gate: Gate) async { if db.onSave != nil { _ = await gate.wait() } }
  func letGo(_ gate: Gate) { db.onSave = nil; while gate.count > 0 { gate.release() } }
  /// Nothing that a screen could show has a name in it. Test files have an "x" or a "Trip" in theirs.
  func showsNoName(_ a: VaultModel) -> Bool { a.tree.items.isEmpty && a.store.tree.items.isEmpty && [a.imports.progress, a.activity, a.message].allSatisfy { !($0 ?? "").contains("x.") && !($0 ?? "").contains("Trip") } }
  func relockQuietly(_ a: VaultModel) async { a.message = nil; a.lock(); await a.unlock() }

  // MARK: Folders

  @Test func aDroppedFolderKeepsItsStructure() async throws {
    let a = await device(); let base = try onDisk("Trip/Day 1/Morning/a.txt", "Trip/Day 1/b.txt", "Trip/c.txt", "Trip/Empty/", "Trip/.hidden", "Trip/Tool.app/Contents/x.txt", "loose.txt")
    try FileManager.default.createSymbolicLink(at: base.appending(path: "Trip/link"), withDestinationURL: base.appending(path: "loose.txt"))
    await a.add([base.appending(path: "Trip"), base.appending(path: "loose.txt")], to: "")
    #expect(paths(a) == ["Trip", "Trip/Day 1", "Trip/Day 1/a.txt", "Trip/Day 1/b.txt", "Trip/Empty", "Trip/c.txt", "loose.txt"])
    #expect(try await content(a, try get(a, "a.txt")) == "Trip/Day 1/Morning/a.txt")
    #expect(a.message == "Added 7. The originals are still where they were.\nSkipped 3 hidden files, links or packages.\nThe vault has two levels of folders. Files from deeper folders (1) went into the folder above.", "\(a.message ?? "")")
    #expect(a.imports.progress == nil && files().isEmpty && pending == 0)
    let b = await device("b"); #expect(paths(b) == paths(a))
  }
  @Test func anEmptyFolderIsAdded() async throws {
    let a = await device(); await a.add([try onDisk("Trip/").appending(path: "Trip")], to: ""); #expect(paths(a) == ["Trip"] && a.message?.hasPrefix("Added 1.") == true)
  }
  /// The first save is the folder's.
  @Test func nothingFromAFolderThatFailsLandsElsewhere() async throws {
    let a = await device(); let base = try onDisk("Trip/Sub/a.txt", "Trip/b.txt", "loose.txt"); db.failSaves = [CKError(.quotaExceeded)]
    await a.add([base.appending(path: "Trip"), base.appending(path: "loose.txt")], to: ""); #expect(paths(a) == ["loose.txt"] && db.count("Items") == 1)
    let lines = (a.message ?? "").split(separator: "\n"); #expect(lines.count == 5 && lines.first == "Not added:")
    for path in ["Trip: Your iCloud storage is full", "Trip/Sub: ", "Trip/Sub/a.txt: ", "Trip/b.txt: "] { #expect(lines.contains { $0.hasPrefix(path) }, "\(path)") }
  }
  @Test func aFailureInTheMiddleDoesNotStopTheRest() async throws {
    let a = await device(); let base = try onDisk("Trip/1.txt", "Trip/2.txt", "Trip/3.txt"); let db = db; var pieces = 0
    db.onSave = { name in await MainActor.run { if name.hasSuffix(".0") { pieces += 1; if pieces == 2 { db.failSaves = [CKError(.quotaExceeded)] } } } }
    await a.add([base.appending(path: "Trip"), base.appending(path: "gone.txt")], to: "")
    #expect(paths(a) == ["Trip", "Trip/1.txt", "Trip/3.txt"]); #expect(a.message?.contains("Trip/2.txt: Your iCloud storage is full") == true && a.message?.contains("gone.txt: ") == true)
  }
  @Test func theSameFolderTwiceGetsANumber() async throws {
    let a = await device(); let trip = try onDisk("Trip/a.txt").appending(path: "Trip"); await a.add([trip, trip], to: ""); #expect(paths(a) == ["Trip", "Trip 2", "Trip 2/a.txt", "Trip/a.txt"])
    async let one: Void = a.add([trip], to: ""); async let two: Void = a.add([trip], to: ""); _ = await (one, two)
    #expect(top(a).count == 4 && Set(top(a)).count == 4 && paths(a).count == 8, "\(paths(a))")
  }
  @Test(arguments: [false, true]) func aFolderWaitsAndRetriesLikeAFile(isLocked: Bool) async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(5); let trip = try onDisk("Trip/x.txt").appending(path: "Trip"); db.offline = true
    let add = Task { await a.add([trip], to: "") }; try await wait { a.imports.progress?.contains("Waiting for iCloud") == true }; #expect(a.imports.progress?.contains("Waiting for iCloud") == true)
    if isLocked { a.lock() }; db.loseReply = true; db.offline = false; await add.value
    if isLocked { #expect(showsNoName(a) && a.message == nil); await a.unlock() }
    #expect(paths(a) == ["Trip", "Trip/x.txt"] && db.count("Items") == 2 && a.message?.hasPrefix("Added 2.") == true)
  }

  // MARK: One queue

  @Test func filesAddedLaterJoinTheQueue() async throws {
    let a = await device(); let gate = hold(pieces: true); var isFirstDone = false; let (x, y, z) = (try src("1.txt", "1"), try src("2.txt", "2"), try src("3.txt", "3"))
    let first = Task { await a.add([x], to: ""); isFirstDone = true }; try await wait { gate.count == 1 }
    let second = Task { await a.add([y, z], to: "") }; try await wait { a.imports.progress?.contains("of 3") == true }; try await settle(); #expect(gate.count == 1, "one file at a time")
    gate.release(); await first.value; try await wait { gate.count == 1 }; #expect(isFirstDone && top(a) == ["1.txt"] && a.message == nil, "the first call is back, and the queue goes on")
    letGo(gate); await second.value; #expect(top(a) == ["1.txt", "2.txt", "3.txt"] && a.message == "Added 3. The originals are still where they were." && a.imports.progress == nil)
  }
  @Test func theVaultStaysUsableDuringAnImport() async throws {
    let a = await device(); await a.add([try src("old.txt", "old")], to: ""); await a.addFolder(named: "d", in: ""); a.message = nil; let gate = hold(pieces: true); let x = try src("x.txt", "1")
    let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }; #expect(a.activity == nil && a.imports.progress != nil)
    await a.rename(try get(a, "old.txt"), to: "new.txt"); await a.move([try get(a, "new.txt").id], to: try get(a, "d").id); await a.show(try get(a, "new.txt"))
    #expect(a.preview != nil && a.message == nil && paths(a) == ["d", "d/new.txt"] && a.imports.progress != nil); letGo(gate); await add.value; #expect(paths(a) == ["d", "d/new.txt", "x.txt"])
  }
  @Test func pickedCopiesGoAwayOneByOne() async throws {
    let a = await device(); let base = try onDisk("Picked-1/1.txt", "Picked-2/2.txt", "Picked-3/3.txt"); let copies = [1, 2].map { base.appending(path: "Picked-\($0)/\($0).txt") }; let third = base.appending(path: "Picked-3/3.txt")
    func left() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).sorted() }
    let gate = hold(pieces: true); let add = Task { await a.addPicked(copies, missing: 2, to: "") }; try await wait { gate.count == 1 }; #expect(left().count == 3)
    let more = Task { await a.addPicked([third], to: "") }; gate.release(); try await wait { gate.count == 1 }; #expect(left() == ["Picked-2", "Picked-3"]); #expect(a.message == nil)
    a.imports.cancel(); letGo(gate); await add.value; await more.value; #expect(left().isEmpty, "a cancelled one goes away too"); #expect(a.message?.contains("2 couldn’t be read from Photos") == true && a.message?.contains("Cancelled") == true, "\(a.message ?? "")")
  }

  // MARK: Free names

  @Test func aRenameDuringAnUploadTakesTheName() async throws {
    let a = await device(); await a.add([try src("a.txt", "old")], to: ""); let gate = hold(pieces: true); let new = try src("b.txt", "new"); let add = Task { await a.add([new], to: "") }; try await wait { gate.count == 1 }
    await a.rename(try get(a, "a.txt"), to: "b.txt"); letGo(gate); await add.value; #expect(top(a) == ["b 2.txt", "b.txt"]); #expect(try await content(a, try get(a, "b 2.txt")) == "new")
  }
  /// The listing can wait for a connection for minutes, and its name is already chosen.
  @Test func aRenameDuringAListingAvoidsItsName() async throws {
    let a = await device(); await a.add([try src("a.txt", "old")], to: ""); let gate = hold(listings: true); let new = try src("b.txt", "new"); let add = Task { await a.add([new], to: "") }; try await wait { gate.count == 1 }
    db.onSave = nil; await a.rename(try get(a, "a.txt"), to: "b.txt"); letGo(gate); await add.value; #expect(top(a) == ["b 2.txt", "b.txt"]); #expect(try await content(a, try get(a, "b.txt")) == "new")
  }
  /// The other way around: the rename is on its way when the import looks for a name.
  @Test func anImportAvoidsTheNameOfAnUnfinishedRename() async throws {
    let a = await device(); await a.add([try src("a.txt", "old")], to: ""); let gate = hold(pieces: true, listings: true); let new = try src("b.txt", "new"); let add = Task { await a.add([new], to: "") }; try await wait { gate.count == 1 }
    let old = try get(a, "a.txt"); let rename = Task { await a.rename(old, to: "b.txt") }; try await wait { gate.count == 2 }; gate.release(); try await wait { gate.count == 2 }; letGo(gate); await add.value; await rename.value; #expect(top(a) == ["b 2.txt", "b.txt"])
  }
  @Test func movingTheFolderDuringAnImportTakesItsFilesAlong() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let gate = hold(pieces: true); let trip = try onDisk("Trip/x.txt").appending(path: "Trip"); let add = Task { await a.add([trip], to: "") }
    try await wait { gate.count == 1 }; await a.move([try get(a, "Trip").id], to: try get(a, "d").id); letGo(gate); await add.value; #expect(paths(a) == ["d", "d/Trip", "d/Trip/x.txt"])
  }
  @Test func aRestoredItemKeepsItsNameDuringAnImport() async throws {
    let a = await device(); await a.add([try src("old.txt", "1")], to: ""); let gate = hold(pieces: true); let x = try src("x.txt", "1"); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    let old = try get(a, "old.txt"); await a.moveToTrash(old); await a.restore(old); #expect(top(a) == ["old.txt"]); letGo(gate); await add.value
  }
  @Test(arguments: [false, true]) func aLockForgetsNoTakenName(unlocks: Bool) async throws {
    let a = await device(); await a.add([try src("x.txt", "old")], to: ""); let gate = hold(pieces: true); let (new, y) = (try onDisk("x.txt").appending(path: "x.txt"), try src("y.x.txt", "1")); let add = Task { await a.add([new, y], to: "") }
    try await wait { gate.count == 1 }; a.lock(); #expect(showsNoName(a)); if unlocks { await a.unlock() }
    gate.release(); try await wait { gate.count == 1 }; if !unlocks { #expect(showsNoName(a) && a.imports.progress != nil) } else { #expect(top(a) == ["x 2.txt", "x.txt"], "a file that finishes after the unlock shows up") }
    letGo(gate); await add.value; if !unlocks { #expect(showsNoName(a) && a.message == nil); await a.unlock() }
    #expect(top(a) == ["x 2.txt", "x.txt", "y.x.txt"]); #expect(try await content(a, try get(a, "x 2.txt")) == "x.txt")
  }
  @Test func aFolderCreatedAfterALockAvoidsATakenName() async throws {
    let a = await device(); await a.addFolder(named: "Trip", in: ""); let gate = hold(pieces: true); let (x, trip) = (try src("x.txt", "1"), try onDisk("Trip/a.x.txt").appending(path: "Trip"))
    let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }; let folder = Task { await a.add([trip], to: "") }; a.lock(); letGo(gate); await add.value; await folder.value; #expect(showsNoName(a))
    await a.unlock(); #expect(paths(a) == ["Trip", "Trip 2", "Trip 2/a.x.txt", "x.txt"])
  }
  @Test func aNameFromAnotherDeviceIsRememberedThroughALock() async throws {
    let a = await device(); let b = await device("b"); let gate = hold(pieces: true); let x = try onDisk("x.txt").appending(path: "x.txt"); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    db.onSave = nil; await b.add([try src("x.txt", "theirs")], to: ""); await a.refresh(); #expect(top(a) == ["x.txt"]); a.lock(); letGo(gate); await add.value; await a.unlock()
    #expect(top(a) == ["x 2.txt", "x.txt"]); #expect(try await content(a, try get(a, "x.txt")) == "theirs")
  }
  /// The stand-in lists 2 records per page.
  @Test(arguments: [1, 2]) func aFailedRefreshForgetsNoTakenName(page: Int) async throws {
    let a = await device(); await a.add([try src("1.txt", "1"), try src("2.txt", "1"), try src("x.txt", "old")], to: ""); let gate = hold(pieces: true); let new = try onDisk("x.txt").appending(path: "x.txt")
    let add = Task { await a.add([new], to: "") }; try await wait { gate.count == 1 }; a.lock(); var asked = 0
    db.onChanges = { zone in if zone == "Items" { try await MainActor.run { asked += 1; if asked == page { throw CKError(.networkFailure) } } } }
    await a.unlock(); #expect(asked == page && a.tree.items.count == (page - 1) * 2); db.onChanges = nil; letGo(gate); await add.value
    await relockQuietly(a); #expect(top(a) == ["1.txt", "2.txt", "x 2.txt", "x.txt"])
  }
  @Test func aFolderMadeAfterAFailedRefreshKeepsItsName() async throws {
    let a = await device(); let gate = hold(pieces: true); let (x, trip) = (try src("x.txt", "1"), try onDisk("Trip/a.x.txt").appending(path: "Trip")); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    let folder = Task { await a.add([trip], to: "") }; a.lock(); db.failNext = .networkFailure; await a.unlock(); #expect(a.message != nil); await a.addFolder(named: "Trip", in: ""); #expect(top(a) == ["Trip"])
    a.lock(); letGo(gate); await add.value; await folder.value; await a.unlock(); #expect(paths(a) == ["Trip", "Trip 2", "Trip 2/a.x.txt", "x.txt"])
  }

  // MARK: An import that starts without the whole list

  /// The photo picker can finish after the lock. The names come from iCloud then, page by page, and the import waits for a connection like an upload.
  @Test(arguments: [false, true]) func pickedFilesThatComeAfterALockAvoidTakenNames(isOffline: Bool) async throws {
    let a = await device(); await a.add([try src("1.txt", "1"), try src("2.txt", "1"), try src("x.txt", "old")], to: ""); await a.refresh(); a.message = nil; a.lock(); a.store.retryDelay = .milliseconds(5); var asked = 0
    if isOffline { db.onChanges = { zone in if zone == "Items" { try await MainActor.run { asked += 1; if asked == 2 { throw CKError(.networkFailure) } } } } }
    await a.addPicked([try onDisk("Picked/x.txt").appending(path: "Picked/x.txt")], to: ""); #expect(showsNoName(a) && a.message == nil && (!isOffline || asked == 3))
    db.onChanges = nil; await a.unlock(); #expect(top(a) == ["1.txt", "2.txt", "x 2.txt", "x.txt"], "\(top(a))"); #expect(try await content(a, try get(a, "x.txt")) == "old")
  }
  @Test func aFolderDroppedDuringTheFirstRefreshGetsAFreeName() async throws {
    let a = await device(); await a.addFolder(named: "Trip", in: ""); await a.refresh(); a.lock(); let trip = try onDisk("Trip/x.txt").appending(path: "Trip"); let gate = Gate()
    db.onPage = { _ = await gate.wait() }; let unlock = Task { await a.unlock() }; try await wait { gate.count == 1 }; db.onPage = nil; await a.add([trip], to: ""); gate.release(); await unlock.value
    #expect(paths(a) == ["Trip", "Trip 2", "Trip 2/x.txt"], "\(paths(a))")
  }
  @Test func aFileDroppedAfterAFailedRefreshGetsAFreeName() async throws {
    let a = await device(); await a.add([try src("x.txt", "old")], to: ""); await a.refresh(); a.lock(); db.failNext = .networkFailure; await a.unlock(); #expect(a.tree.items.isEmpty)
    await a.add([try onDisk("x.txt").appending(path: "x.txt")], to: ""); await a.refresh(); #expect(top(a) == ["x 2.txt", "x.txt"], "\(top(a))")
  }
  /// A folder is the first thing that needs a name, and nothing was saved yet.
  @Test func cancelEndsTheWaitForTheNames() async throws {
    let a = await device(); a.lock(); a.store.retryDelay = .seconds(30); db.offline = true; let trip = try onDisk("Trip/x.txt").appending(path: "Trip"); let add = Task { await a.add([trip], to: "") }
    try await wait { a.imports.progress?.contains("Waiting for iCloud") == true }; let start = ContinuousClock.now; #expect(db.saveTimes.isEmpty && showsNoName(a)); a.imports.cancel(); await add.value; #expect(.now - start < .seconds(20) && a.imports.progress == nil)
    db.offline = false; await a.unlock(); #expect(a.message == "Cancelled. Added 0 of 2." && a.tree.items.isEmpty, "\(a.message ?? "")")
  }

  // MARK: Names of unfinished saves

  @Test func aDroppedFolderAvoidsTheNameOfANewFolder() async throws {
    let a = await device(); let trip = try onDisk("Trip/").appending(path: "Trip"); let gate = hold(listings: true); let new = Task { await a.addFolder(named: "Trip", in: "") }; try await wait { gate.count == 1 }
    let add = Task { await a.add([trip], to: "") }; try await wait { gate.count == 2 }; letGo(gate); await new.value; await add.value; #expect(top(a) == ["Trip", "Trip 2"], "\(top(a))")
  }
  /// Two files with one name go into a folder, both by moves, or one by a slow rename or a restore.
  @Test(arguments: ["move", "rename", "restore"]) func overlappingChangesNeverShareAName(first: String) async throws {
    let a = await device(); for name in ["d", "e"] { await a.addFolder(named: name, in: "") }; let (d, e) = (try get(a, "d"), try get(a, "e")); await a.add([try src("x.txt", "1")], to: first == "move" ? "" : d.id); let one = try get(a, "x.txt")
    if first == "rename" { await a.rename(one, to: "y.txt") }; await a.add([try src("x.txt", "2")], to: e.id); let two = try #require(a.tree.children(of: e.id).first); if first == "restore" { await a.moveToTrash(one) }
    let gate = hold(listings: true); let slow = Task { switch first { case "move": await a.move([one.id], to: d.id); case "rename": await a.rename(one, to: "x.txt"); default: await a.restore(one) } }; try await wait { gate.count == 1 }
    let move = Task { await a.move([two.id], to: d.id) }; try await wait { gate.count == 2 }; letGo(gate); await slow.value; await move.value; #expect(a.tree.children(of: d.id).map(\.name) == ["x 2.txt", "x.txt"], "\(paths(a))")
  }
  /// The list after the unlock still has the old name.
  @Test func aRenameThatEndsAfterAnUnlockKeepsItsName() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); let gate = hold(listings: true); let rename = Task { await a.rename(d, to: "Trip") }; try await wait { gate.count == 1 }
    await relockQuietly(a); #expect(top(a) == ["d"]); letGo(gate); await rename.value; await a.addFolder(named: "Trip", in: ""); #expect(top(a) == ["Trip", "Trip 2"], "\(top(a))")
  }
  @Test func aNameIsFreeAgainAfterAFailedSave() async throws {
    let a = await device(); db.failSaves = [CKError(.quotaExceeded)]; await a.addFolder(named: "Trip", in: ""); #expect(top(a).isEmpty); await a.addFolder(named: "Trip", in: ""); #expect(top(a) == ["Trip"])
  }

  // MARK: Deleted during an import

  /// The folder goes while the first file uploads, or while the listing of that file is on its way.
  @Test(arguments: [false, true]) func nothingLandsAtTheTopWhenTheFolderIsDeleted(isListing: Bool) async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); let (x, y) = (try src("x.txt", "1"), try src("y.x.txt", "2")); let gate = hold(pieces: !isListing, listings: isListing)
    let add = Task { await a.add([x, y], to: d.id) }; try await wait { gate.count == 1 }; db.onSave = nil; await a.moveToTrash(d); await a.deleteForever(d); #expect(a.tree.items.isEmpty); letGo(gate); await add.value
    #expect(a.message == "Not added:\nx.txt: Its folder was deleted.\ny.x.txt: Its folder was deleted.", "\(a.message ?? "")"); await a.refresh(); #expect(db.count("Items") == 0 && db.count("Pieces") == 0 && pending == 0 && a.tree.items.isEmpty, "\(top(a))")
  }
  /// The files stay with their folder, so they go when it is deleted.
  @Test func aFolderInTheTrashStillTakesItsFiles() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); let x = try src("x.txt", "1"); let gate = hold(pieces: true); let add = Task { await a.add([x], to: d.id) }; try await wait { gate.count == 1 }
    await a.moveToTrash(d); letGo(gate); await add.value; #expect(top(a).isEmpty && a.message?.hasPrefix("Added 1.") == true); await a.restore(d); #expect(paths(a) == ["d", "d/x.txt"])
  }
  /// The reply to the listing got lost. The owner deletes the file before the next try, or while that one is on its way.
  @Test(arguments: [false, true]) func aRetryBringsNothingBack(isOnItsWay: Bool) async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(isOnItsWay ? 5 : 2000); let f = try bigFile(); let gate = Gate(); let db = db; db.loseReply = true
    if isOnItsWay { db.onSave = { if !$0.contains("."), !db.loseReply { db.onSave = nil; _ = await gate.wait() } } }; let add = Task { await a.add([f], to: "") }
    try await wait { isOnItsWay ? gate.count == 1 : db.count("Items") == 1 }; await a.refresh(); let x = try get(a, "x.txt"); await a.moveToTrash(x); await a.deleteForever(x); #expect(db.count("Items") == 0 && db.count("Pieces") == 0)
    gate.release(); await add.value; #expect(db.count("Items") == 0 && a.tree.items.isEmpty && a.message == "Not added:\nx.txt: It was deleted.", "\(a.message ?? "")"); await a.refresh(); #expect(a.tree.items.isEmpty && pending == 0)
  }
  /// The listing arrives and its reply is late. The owner moves what arrived to another place, and deletes the old folder forever.
  @Test(arguments: [false, true], [false, true]) func whatWasMovedOutOfADeletedFolderStays(isFolder: Bool, isLocked: Bool) async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); let base = try onDisk("Trip/x.txt"); let name = isFolder ? "Trip" : "x.txt"; let gate = Gate(); let db = db
    db.onReply = { if !$0.contains(".") { db.onReply = nil; _ = await gate.wait() } }; let add = Task { await a.add([base.appending(path: isFolder ? "Trip" : "Trip/x.txt")], to: d.id) }; try await wait { gate.count == 1 }
    await a.refresh(); await a.move([try get(a, name).id], to: ""); await a.moveToTrash(d); await a.deleteForever(d); #expect(top(a) == [name] && a.message == nil); if isLocked { a.lock() }; gate.release(); await add.value
    if isLocked { #expect(showsNoName(a)); await a.unlock() }; #expect(a.message?.hasPrefix("Added \(isFolder ? 2 : 1).") == true && pending == 0, "\(a.message ?? "")")
    await a.refresh(); #expect(paths(a) == (isFolder ? ["Trip", "Trip/x.txt"] : ["x.txt"]), "\(paths(a))"); #expect(try await content(a, try get(a, "x.txt")) == "Trip/x.txt")
  }
  /// Lets the listing arrive without a reply after Delete Forever has read the list and before the folder is gone.
  func arriveInADeletedFolder(_ a: VaultModel) async throws {
    await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.moveToTrash(d); let f = try bigFile(); let gate = hold(listings: true); let db = db; let add = Task { await a.add([f], to: d.id) }; try await wait { gate.count == 1 }
    db.onDelete = { await MainActor.run { db.loseReply = true; gate.release() }; try? await self.wait { db.count("Items") == 2 } }; db.onSave = nil; await a.deleteForever(d); await add.value
  }
  @Test func aFileThatArrivedInADeletedFolderGoesAway() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(20); try await arriveInADeletedFolder(a); #expect(a.message == "Not added:\nx.txt: Its folder was deleted.", "\(a.message ?? "")")
    #expect(db.count("Items") == 0 && pending == 1, "the pieces go with the next refresh"); await a.refresh(); #expect(a.tree.items.isEmpty && db.count("Pieces") == 0 && pending == 0, "\(top(a))")
  }
  /// iCloud can't be asked where the file is, or can't delete it. The next refresh shows it at the top then, and it is whole.
  @Test(arguments: [false, true]) func aFileThatICloudKeepsLosesNothing(isFound: Bool) async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(1); a.store.uploadTries = 3; let db = db; db.onRead = { _ in if isFound { db.failNext = .networkFailure } else { throw CKError(.networkFailure) } }
    try await arriveInADeletedFolder(a); #expect(a.message == "Not added:\nx.txt: iCloud can’t be reached. Check your connection." && pending == 1 && db.count("Pieces") == 10, "\(a.message ?? "")")
    db.onRead = nil; db.failNext = nil; await a.refresh(); #expect(top(a) == ["x.txt"] && pending == 0); #expect(try await content(a, try get(a, "x.txt")).count == 40)
  }
  /// The owner deletes the file while the second try is on its way. That one brings the listing back, and its reply gets lost too.
  @Test func aRetryWithoutAReplyBringsNothingBack() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(5); let f = try bigFile(); let gate = Gate(); let db = db; db.loseReply = true; db.onSave = { if !$0.contains("."), !db.loseReply { db.onSave = nil; _ = await gate.wait() } }
    let add = Task { await a.add([f], to: "") }; try await wait { gate.count == 1 }; await a.refresh(); let x = try get(a, "x.txt"); await a.moveToTrash(x); await a.deleteForever(x); #expect(db.count("Items") == 0 && db.count("Pieces") == 0)
    db.loseReply = true; gate.release(); await add.value; #expect(a.message == "Not added:\nx.txt: It was deleted.", "\(a.message ?? "")"); #expect(db.count("Items") == 0); await a.refresh(); #expect(a.tree.items.isEmpty && pending == 0)
  }
  /// The folder is still there, so the owner can restore it and add to it again.
  @Test func aFolderThatCouldNotBeDeletedTakesFilesAgain() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.moveToTrash(d); await a.refresh(); let db = db; db.onPage = { db.onPage = nil; db.failNext = .networkFailure }
    await a.deleteForever(d); #expect(a.message?.contains("can’t be reached") == true && a.tree.trash.map(\.id) == [d.id], "\(a.message ?? "")"); a.message = nil
    await a.restore(d); await a.add([try src("x.txt", "1")], to: d.id); #expect(paths(a) == ["d", "d/x.txt"] && a.message?.hasPrefix("Added 1.") == true, "\(a.message ?? "")")
  }

  // MARK: Cancel

  /// The first file is 10 pieces, so 3 batches.
  @Test func cancelStopsAtTheNextBatchAndKeepsFinishedFiles() async throws {
    let a = await device(); let (done, big, never) = (try src("1.txt", "1"), try bigFile(), try src("3.txt", "3")); let gate = hold(pieces: true); let add = Task { await a.add([done, big, never], to: "") }
    try await wait { gate.count == 1 }; gate.release(); try await wait { top(a) == ["1.txt"] && gate.count == 1 }; a.imports.cancel(); a.imports.cancel(); letGo(gate); await add.value
    #expect(top(a) == ["1.txt"] && a.message == "Cancelled. Added 1 of 3.", "\(a.message ?? "")"); #expect(db.count("Pieces") == 5 && pending == 1, "cancel deletes nothing itself"); #expect(a.imports.progress == nil && files().isEmpty)
    await a.refresh(); #expect(db.count("Pieces") == 1 && pending == 0); a.message = nil; await a.add([never], to: ""); #expect(top(a) == ["1.txt", "3.txt"] && a.message?.hasPrefix("Added 1.") == true, "the next import starts afresh")
  }
  @Test func cancelDuringTheLastBatchListsNothing() async throws {
    let a = await device(); let gate = hold(pieces: true); let x = try src("x.txt", "1"); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    a.imports.cancel(); letGo(gate); await add.value; #expect(db.count("Items") == 0 && db.count("Pieces") == 1 && pending == 1 && a.message == "Cancelled. Added 0 of 1."); await a.refresh(); #expect(db.count("Pieces") == 0 && pending == 0)
  }
  @Test func cancelEndsAWaitForICloudAtOnce() async throws {
    let a = await device(); a.store.retryDelay = .seconds(30); db.offline = true; let x = try bigFile(); var isBack = false; Task { await a.add([x], to: ""); isBack = true }; try await wait { a.imports.progress?.contains("Waiting for iCloud") == true }
    a.imports.cancel(); try await wait { isBack }; #expect(isBack); #expect(a.message == "Cancelled. Added 0 of 1." && pending == 1)
  }
  @Test(arguments: [false, true], [false, true]) func cancelDuringTheListingLeavesAWholeFile(isLocked: Bool, isLost: Bool) async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(20); let gate = hold(listings: true); let (x, y) = (try bigFile(), try src("y.txt", "1")); let add = Task { await a.add([x, y], to: "") }; try await wait { gate.count == 1 }
    if isLocked { a.lock() }; if isLost { db.loseReply = true }; a.imports.cancel(); letGo(gate); await add.value; if isLocked { #expect(showsNoName(a)); await a.unlock() }
    #expect(top(a) == ["x.txt"] && pending == 0 && a.message == "Cancelled. Added 1 of 2.", "\(a.message ?? "")"); await a.refresh(); #expect(db.count("Pieces") == 10); #expect(try await content(a, try get(a, "x.txt")).count == 40)
  }
  /// The listing never gets a reply, although it did arrive. The next refresh decides.
  @Test func aCancelledListingWithoutAReplyIsWholeOrAbsent() async throws {
    let a = await device(); a.store.uploadTries = 1; let gate = hold(listings: true); let x = try bigFile(); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    db.loseReply = true; a.imports.cancel(); letGo(gate); await add.value; #expect(pending == 1 && db.count("Pieces") == 10); await a.refresh(); #expect(top(a) == ["x.txt"] && pending == 0); #expect(try await content(a, try get(a, "x.txt")).count == 40)
  }
  @Test func filesAddedAfterACancelStillArrive() async throws {
    let a = await device(); let gate = hold(pieces: true); let (x, y, z) = (try bigFile(), try src("y.txt", "1"), try src("z.txt", "1")); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    let queued = Task { await a.add([y], to: "") }; try await settle(); a.imports.cancel(); let later = Task { await a.add([z], to: "") }; try await settle(); letGo(gate); await add.value; await queued.value; await later.value
    #expect(top(a) == ["z.txt"] && a.message == "Cancelled. Added 1 of 3.", "\(a.message ?? "")")
  }
  @Test func aLateCallbackLeavesStoppingOnScreen() async throws {
    let a = await device(); a.store.retryDelay = .milliseconds(5); let gate = hold(listings: true); let (x, y) = (try src("x.txt", "1"), try src("y.txt", "1")); let add = Task { await a.add([x, y], to: "") }; try await wait { gate.count == 1 }
    a.imports.cancel(); db.offline = true; let tries = db.saveTimes.count; letGo(gate); try await wait { db.saveTimes.count > tries + 1 }; #expect(a.imports.progress == "Stopping…"); db.offline = false; await add.value; #expect(a.message == "Cancelled. Added 1 of 2.")
  }
  /// The cancel came too late for the first file, and the second one was added after it.
  @Test func aCancelThatStoppedNothingIsNotInTheSummary() async throws {
    let a = await device(); let gate = hold(listings: true); let (x, z) = (try src("x.txt", "1"), try src("z.txt", "1")); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    a.imports.cancel(); let later = Task { await a.add([z], to: "") }; try await settle(); letGo(gate); await add.value; await later.value; #expect(top(a) == ["x.txt", "z.txt"] && a.message == "Added 2. The originals are still where they were.", "\(a.message ?? "")")
  }

  // MARK: Copies from Photos

  /// The copies can take minutes, so the line shows from the start, through a lock and an unlock too.
  @Test func theLineShowsWhilePhotosAreCopied() async throws {
    let a = await device(); let gate = Gate(); let x = try onDisk("Picked/x.txt").appending(path: "Picked/x.txt"); let add = Task { await a.addPicked(2, to: "") { _ = await gate.wait(); return [x] } }
    try await wait { gate.count == 1 }; #expect(a.imports.progress == "Preparing…"); a.lock(); #expect(a.imports.progress == "Preparing…" && showsNoName(a)); await a.unlock(); #expect(a.imports.progress == "Preparing…")
    gate.release(); await add.value; #expect(top(a) == ["x.txt"] && a.imports.progress == nil && a.message?.contains("1 couldn’t be read from Photos.") == true, "\(a.message ?? "")")
  }
  /// The cancel ended the import before them, but not the copying.
  @Test func theLineShowsWhilePhotosAreCopiedAfterACancel() async throws {
    let a = await device(); let (saves, copies) = (hold(listings: true), Gate()); let (x, y, z) = (try src("x.txt", "1"), try src("y.txt", "1"), try onDisk("Picked/z.txt").appending(path: "Picked/z.txt")); let add = Task { await a.add([x, y], to: "") }
    try await wait { saves.count == 1 }; a.imports.cancel(); let photos = Task { await a.addPicked(1, to: "") { _ = await copies.wait(); return [z] } }; try await wait { copies.count == 1 }; #expect(a.imports.progress == "Stopping…")
    letGo(saves); await add.value; #expect(a.imports.progress == "Preparing…"); copies.release(); await photos.value; #expect(top(a) == ["x.txt", "z.txt"] && a.message == "Cancelled. Added 2 of 3.", "\(a.message ?? "")")
  }
  @Test func cancelWhilePhotosAreCopiedAddsNothing() async throws {
    let a = await device(); let gate = Gate(); let x = try onDisk("Picked/x.txt").appending(path: "Picked/x.txt"); let add = Task { await a.addPicked(3, to: "") { _ = await gate.wait(); return [x] } }; try await wait { gate.count == 1 }
    a.imports.cancel(); #expect(a.imports.progress == "Stopping…"); gate.release(); await add.value; #expect(a.tree.items.isEmpty && a.message == "Cancelled. Added 0 of 3." && !FileManager.default.fileExists(atPath: x.path), "\(a.message ?? "")")
  }
  /// Does what `PickedMedia` does. The queue makes the folder that holds the copies.
  func pick(_ name: String) throws -> URL {
    let own = dir.appending(path: "a/Picked/\(UUID().uuidString)"); try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
    let copy = own.appending(path: name); try Data("photo".utf8).write(to: copy); return copy
  }
  /// The system can still copy a photo after the cancel, and then nobody gets the file. It can even start after the import has ended.
  @Test func aCancelLeavesNoReadablePhoto() async throws {
    let a = await device(); await a.add([try src("old.txt", "old")], to: ""); await a.show(try get(a, "old.txt")); let open = try #require(a.preview); #expect(cached().count == 1); let gate = Gate(); var late: URL?
    let add = Task { await a.addPicked(1, to: "") { _ = await gate.wait(); late = try? self.pick("late.txt"); return [] } }; try await wait { gate.count == 1 }; a.imports.cancel(); gate.release(); await add.value
    #expect(late != nil && files().count == 1, "\(files())"); #expect(throws: (any Error).self, "nothing takes a copy now") { try self.pick("later.txt") }
    #expect(FileManager.default.fileExists(atPath: open.path) && cached().count == 1, "the open file and the cache stay")
  }
  /// One joins the queue before the cancelled import ends, and one starts right after it.
  @Test func photosPickedAfterACancelKeepTheirCopies() async throws {
    let a = await device(); let (first, second) = (Gate(), Gate()); let add = Task { await a.addPicked(1, to: "") { _ = await first.wait(); return [] } }; try await wait { first.count == 1 }; a.imports.cancel()
    let next = Task { await a.addPicked(1, to: "") { let copy = try? self.pick("y.txt"); _ = await second.wait(); return [copy].compactMap(\.self) } }; try await wait { second.count == 1 }; first.release(); await add.value; second.release(); await next.value
    await a.addPicked(1, to: "") { [try? self.pick("z.txt")].compactMap(\.self) }; #expect(top(a) == ["y.txt", "z.txt"] && files().isEmpty, "\(a.message ?? "")")
  }

  // MARK: Summary and lock

  @Test func failuresWaitForTheUnlock() async throws {
    let a = await device(); let gate = hold(pieces: true); let (x, gone) = (try src("x.txt", "1"), dir.appending(path: "gone.x.txt")); let add = Task { await a.add([x, gone], to: "") }; try await wait { gate.count == 1 }
    a.lock(); letGo(gate); await add.value; #expect(showsNoName(a) && a.message == "1 of 2 files weren’t added."); a.message = nil
    db.failNext = .networkFailure; await a.unlock(); #expect(a.message?.contains("Not added:\ngone.x.txt: ") == true && a.message?.contains("can’t be reached") == true, "a failed refresh doesn't replace it: \(a.message ?? "")")
    await relockQuietly(a); #expect(a.message == nil, "read once is enough")
  }
  /// Nobody may be at the Mac when a long import ends, and the vault locks after 5 minutes.
  @Test func aSummaryThatNobodyClosedComesBack() async throws {
    let a = await device(); await a.add([dir.appending(path: "gone.x.txt")], to: ""); let summary = a.message; #expect(summary?.contains("gone.x.txt") == true)
    a.lock(); #expect(showsNoName(a) && a.message == nil); await a.unlock(); #expect(a.message == summary)
  }
  @Test func securityAccessLastsUntilTheFilesAreDone() async throws {
    Scoped.on = true; defer { Scoped.on = false; Scoped.open = [] }
    let a = await device(); let gate = hold(pieces: true); let trip = try onDisk("Trip/1.txt", "Trip/2.txt").appending(path: "Trip"); let y = try src("y.txt", "1"); let add = Task { await a.add([trip], to: "") }; try await wait { gate.count == 1 }
    let more = Task { await a.add([y], to: "") }; try await settle(); #expect(Scoped.open == [trip.path, y.path]); letGo(gate); await add.value; await more.value; #expect(Scoped.open.isEmpty)
  }
  @Test func aLockForgetsNoTakenNameInAFolder() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d").id; await a.add([try src("x.txt", "old")], to: d); let gate = hold(pieces: true); let new = try onDisk("x.txt").appending(path: "x.txt")
    let add = Task { await a.add([new], to: d) }; try await wait { gate.count == 1 }; a.lock(); letGo(gate); await add.value; await a.unlock(); #expect(paths(a) == ["d", "d/x 2.txt", "d/x.txt"])
  }
  @Test func aChangeToTheOriginalDuringAnUploadChangesNothing() async throws {
    let a = await device(); let x = try bigFile(); let old = try String(contentsOf: x, encoding: .utf8); let gate = hold(pieces: true); let add = Task { await a.add([x], to: "") }; try await wait { gate.count == 1 }
    let h = try FileHandle(forWritingTo: x); try h.write(contentsOf: Data(String(repeating: "#", count: 40).utf8)); try h.close(); letGo(gate); await add.value; #expect(try await content(a, try get(a, "x.txt")) == old)
  }
  @Test func twoEqualNamesWhileLocked() async throws {
    let a = await device(); let gate = hold(pieces: true); let (x, y) = (try src("x.txt", "1"), try onDisk("x.txt").appending(path: "x.txt")); let add = Task { await a.add([x, y], to: "") }; try await wait { gate.count == 1 }
    a.lock(); letGo(gate); await add.value; await a.unlock(); #expect(top(a) == ["x 2.txt", "x.txt"])
  }

  /// The vault has two levels of folders. What lies deeper moves up, also while the vault locks, and equal names stay apart.
  @Test(arguments: [0, 1, 2]) func deepFoldersMoveUp(level: Int) async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d").id; await a.addFolder(named: "e", in: d); let e = try get(a, "e").id
    let base = try onDisk("Trip/Japan/Raw/x.txt"); _ = try onDisk("Trip/Japan/x.txt"); a.message = nil; let gate = hold(listings: true)
    let add = Task { await a.add([base.appending(path: "Trip")], to: ["", d, e][level]) }; if level < 2 { try await wait { gate.count == 1 }; a.lock() }; letGo(gate); await add.value; await a.unlock()
    let paths = Set(a.tree.exportPlan(a.tree.children(of: "").map(\.id)).map { $0.path.joined(separator: "/") }).subtracting(["d", "d/e"])
    #expect(paths == [["Trip", "Trip/Japan", "Trip/Japan/x.txt", "Trip/Japan/x 2.txt"], ["d/Trip", "d/Trip/x.txt", "d/Trip/x 2.txt"], ["d/e/x.txt", "d/e/x 2.txt"]][level], "\(paths)")
    #expect(a.message?.contains("two levels") == true, "\(a.message ?? "nil")")
  }
}
