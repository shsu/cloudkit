import CloudKit
import Foundation
import Observation
import Testing
@testable import App

/// Counts the writes to it, in itself. Each one encodes every position.
nonisolated final class CountedDefaults: UserDefaults {
  var writes: Int { get { integer(forKey: "writes") } set { set(newValue, forKey: "writes") } }
  override func set(_ value: Any?, forKey key: String) { if key == "positions" { writes += 1 }; super.set(value, forKey: key) }
}

extension T {
  /// Another device. All devices here share one defaults store, so without this it would start with what the first one left there.
  func other(_ n: String = "b") async -> VaultModel { UserDefaults.standard.removeObject(forKey: "positions"); return await device(n) }
  /// The same device after the app was quit.
  func restarted(_ n: String = "a") async -> VaultModel { await device(n) }
  func onServer(_ v: Item) -> Double? { db.value("Positions", v.id, "seconds") as? Double }
  func onDisk() -> String { UserDefaults.standard.data(forKey: "positions").map { String(decoding: $0, as: UTF8.self) } ?? "" }
  func video(_ m: VaultModel, _ n: String = "v.mp4") async throws -> Item { await m.add([try src(n, "abcd")], to: ""); m.message = nil; return try get(m, n) }
  func stopOffline(_ m: VaultModel, _ v: Item, at seconds: Double, duration: Double = 600) async throws { db.offline = true; let tries = db.saveTimes.count; m.stopped(v, at: seconds, duration: duration); try await wait { db.saveTimes.count > tries }; try await settle(); db.offline = false }

  // MARK: Two devices

  @Test func aVideoContinuesOnTheOtherDevice() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200)
    #expect(db.value("Positions", v.id, "duration") as? Double == 600 && db.value("Positions", v.id, "saved") is Date); #expect(b.position(of: v) == nil); await b.refresh(); #expect(b.position(of: v) == 200 && b.continueWatching.map(\.left) == [400])
    b.stopped(v, at: 300, duration: 600); try await wait { onServer(v) == 300 }; await a.refresh(); #expect(a.position(of: v) == 300 && db.names("Positions") == [v.id])
  }
  /// The first stop never arrived, and the second one is newer. The next save of another video sends the first one too.
  @Test(arguments: [false, true]) func theServersCopyWinsAConflictWhenItIsNewer(conflictsThrow: Bool) async throws {
    let a = await device(); let v = try await video(a); let w = try await video(a, "w.mp4"); let b = await other(); db.conflictsThrow = conflictsThrow; try await stopOffline(a, v, at: 100)
    b.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; a.stopped(w, at: 50, duration: 600); try await wait { onServer(w) == 50 && a.position(of: v) == 200 }
    #expect(onServer(v) == 200 && onServer(w) == 50 && a.position(of: v) == 200 && a.message == nil)
  }
  @Test(arguments: [false, true]) func thisDevicesCopyWinsAConflictWhenItIsNewer(conflictsThrow: Bool) async throws {
    let a = await device(); let v = try await video(a); let b = await other(); db.conflictsThrow = conflictsThrow; b.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }
    a.stopped(v, at: 100, duration: 600); try await wait { onServer(v) == 100 }; #expect(onServer(v) == 100 && a.position(of: v) == 100 && a.message == nil); await b.refresh(); #expect(b.position(of: v) == 100)
  }
  /// The Mac stays paused on screen while the owner watches on the phone. Its lock comes later, but its playback ended earlier.
  @Test func aPausedVideoDoesNotOverwriteWhatWasWatchedSince() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); a.stopPlayback = { a.stopped(v, at: 200, duration: 600) }; a.playing(true); a.playing(false)
    b.stopped(v, at: 300, duration: 600); try await wait { onServer(v) == 300 }; a.lock(); try await settle(); #expect(onServer(v) == 300); await a.unlock(pin: "123456"); #expect(a.position(of: v) == 300)
  }
  @Test func aFinishedVideoStaysFinished() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); try await stopOffline(b, v, at: 300); #expect(b.position(of: v) == 300)
    a.stopped(v, at: 595, duration: 600); try await wait { onServer(v) == 595 }; await b.refresh(); #expect(onServer(v) == 595 && b.position(of: v) == nil && b.continueWatching.isEmpty && a.continueWatching.isEmpty)
  }
  @Test func aRenameNeverConflictsWithAPosition() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; await b.rename(v, to: "b.mp4"); #expect(b.message == nil && top(b) == ["b.mp4"])
    a.stopped(v, at: 300, duration: 600); try await wait { onServer(v) == 300 }; #expect(onServer(v) == 300); await a.refresh(); await a.rename(try get(a, "b.mp4"), to: "a.mp4"); #expect(a.message == nil && top(a) == ["a.mp4"] && a.position(of: v) == 300)
  }

  // MARK: Offline

  @Test(arguments: [false, true]) func anOfflineStopIsSentWithTheNextRefreshOrSave(byRefresh: Bool) async throws {
    let a = await device(); let v = try await video(a); let w = try await video(a, "w.mp4"); try await stopOffline(a, v, at: 200); #expect(a.position(of: v) == 200 && onServer(v) == nil && a.message == nil)
    if byRefresh { await a.refresh() } else { a.stopped(w, at: 50, duration: 600) }; try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200 && a.position(of: v) == 200)
    a.stopped(v, at: 250, duration: 600); try await wait { onServer(v) == 250 }; #expect(onServer(v) == 250)
  }
  @Test func anOfflineStopIsSentAfterARestart() async throws {
    let a = await device(); let v = try await video(a); try await stopOffline(a, v, at: 200); let again = await restarted(); try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200 && again.position(of: v) == 200)
    let saves = db.saveTimes.count; await again.refresh(); #expect(db.saveTimes.count == saves, "a sent one isn't sent again")
  }
  /// The iPhone asks for background time until the returned task ends, so it must not end while an older save is still on its way.
  @Test func aNewerStopDuringASaveIsSentToo() async throws {
    let a = await device(); let v = try await video(a); let gate = Gate(); db.onSave = { _ in _ = await gate.wait() }; a.stopped(v, at: 200, duration: 600); try await wait { gate.count == 1 }; #expect(gate.count == 1)
    let last = a.stopped(v, at: 210, duration: 600); db.onSave = nil; gate.release(); await last.value; #expect(onServer(v) == 210 && a.position(of: v) == 210)
  }

  // MARK: Writes to this device's disk

  /// Puts positions on the server as an earlier launch or another device would.
  func seed(_ count: Int) async throws {
    _ = try await db.save(CKRecordZone(zoneName: "Positions")); let zone = CKRecordZone(zoneName: "Positions").zoneID
    _ = try await db.modifyRecords(saving: (0..<count).map { let r = CKRecord(recordType: "Position", recordID: .init(recordName: "\($0)", zoneID: zone)); (r.encryptedValues["seconds"], r.encryptedValues["duration"], r.encryptedValues["saved"]) = (200.0, 600.0, Date.now); return r }, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
  }
  @Test func aPageIsWrittenOnceAndOnlyIfItChangesSomething() async throws {
    try await seed(30); db.pageSize = 10; let defaults = try #require(CountedDefaults(suiteName: nil)); defaults.writes = 0; let first = Positions(database: db, defaults: defaults); await first.refresh(); #expect(first.all.count == 30 && defaults.writes == 3)
    defaults.writes = 0; let again = Positions(database: db, defaults: defaults); #expect(again.all.count == 30); await again.refresh(); #expect(again.all.count == 30 && defaults.writes == 0, "a launch where nothing is new")
  }
  @Test func aRequestIsWrittenOnce() async throws {
    let defaults = try #require(CountedDefaults(suiteName: nil)); defaults.writes = 0; let p = Positions(database: db, defaults: defaults); for n in 0..<30 { p.save(Position(seconds: 200, duration: 600, saved: .now), for: "\(n)") }
    defaults.writes = 0; await p.send(); #expect(db.count("Positions") == 30 && defaults.writes == 1); for n in 0..<30 { p.delete("\(n)") }; defaults.writes = 0; await p.send(); #expect(db.count("Positions") == 0 && defaults.writes == 1)
  }

  // MARK: Lock

  /// The other device saved an older position, so the save at the lock is refused first and has to be tried again.
  @Test func aLockSavesThroughAConflict() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); b.stopped(v, at: 100, duration: 600); try await wait { onServer(v) == 100 }
    db.delay = .milliseconds(10); a.stopPlayback = { a.stopped(v, at: 200, duration: 600) }; a.lock(); #expect(a.phase == .locked && a.continueWatching.isEmpty)
    try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200 && a.phase == .locked && a.message == nil && a.tree.items.isEmpty && a.store.tree.items.isEmpty); await b.refresh(); #expect(b.position(of: v) == 200)
  }
  @Test func anUnlockDuringTheSaveChangesNothing() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); b.stopped(v, at: 100, duration: 600); try await wait { onServer(v) == 100 }; let gate = Gate(); db.onSave = { _ in _ = await gate.wait() }
    a.stopPlayback = { a.stopped(v, at: 200, duration: 600) }; a.lock(); try await wait { gate.count == 1 }; #expect(gate.count == 1); let unlock = Task { await a.unlock(pin: "123456") }; try await wait { !a.tree.items.isEmpty }; #expect(a.position(of: v) == 200)
    db.onSave = nil; gate.release(); await unlock.value; try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200 && a.position(of: v) == 200 && a.message == nil)
  }
  /// What the first screen sees, through observation alone.
  @Test func continueWatchingFollowsPositionsAndEmptiesOnALock() async throws {
    let a = await device(); let v = try await video(a); let w = try await video(a, "w.mp4"); var changes = 0; func watch() { withObservationTracking { _ = a.continueWatching } onChange: { MainActor.assumeIsolated { changes += 1 } } }
    #expect(a.continueWatching.isEmpty); watch(); a.stopped(v, at: 200, duration: 600); #expect(changes == 1); a.stopped(w, at: 100, duration: 600); #expect(a.continueWatching.map(\.item.name) == ["w.mp4", "v.mp4"])
    watch(); a.lock(); #expect(changes == 2 && a.continueWatching.isEmpty); await a.unlock(pin: "123456"); #expect(a.continueWatching.map(\.left) == [500, 400]); await a.moveToTrash(v); #expect(a.continueWatching.map(\.item.name) == ["w.mp4"])
  }

  // MARK: Deleted files

  @Test func deletingForeverDeletesThePositionEverywhere() async throws {
    let a = await device(); await a.addFolder(named: "d", in: ""); let d = try get(a, "d"); await a.add([try src("v.mp4", "abcd")], to: d.id); a.message = nil; let v = try get(a, "v.mp4"); let b = await other(); let c = await other("c")
    a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; await b.refresh(); #expect(b.position(of: v) == 200); try await stopOffline(c, v, at: 300); await a.moveToTrash(d); #expect(a.position(of: v) == 200, "it can still be restored")
    await a.deleteForever(d); try await wait { db.count("Positions") == 0 }; #expect(db.count("Positions") == 0 && a.position(of: v) == nil && a.message == nil); a.stopped(v, at: 400, duration: 600); try await settle(); #expect(a.position(of: v) == nil && db.count("Positions") == 0, "a late stop")
    for m in [b, c] { await m.refresh(); try await settle(); #expect(m.position(of: v) == nil && db.count("Positions") == 0); m.stopped(v, at: 400, duration: 600); try await settle(); #expect(m.position(of: v) == nil && db.count("Positions") == 0); await m.refresh(); #expect(!onDisk().contains(v.id)); m.stopped(v, at: 400, duration: 600); try await settle(); #expect(m.position(of: v) == nil && db.count("Positions") == 0) }
  }
  /// A list that is only half read must not make the other files look deleted.
  @Test func aLockWhileTheListLoadsDeletesNoPosition() async throws {
    let a = await device(); var all: [Item] = []; for n in 1...5 { all.append(try await video(a, "\(n).mp4")) }; for v in all { await a.stopped(v, at: 200, duration: 600).value }; #expect(db.count("Positions") == 5)
    a.lock(); let gate = Gate(); db.onChanges = { if $0 == "Items" { _ = await gate.wait() } }; let unlock = Task { await a.unlock(pin: "123456") }; try await wait { gate.count == 1 }; gate.release(); try await wait { gate.count == 1 && a.store.tree.items.count == 2 }; #expect(a.store.tree.items.count == 2)
    a.lock(); db.onChanges = nil; gate.release(); await unlock.value; try await settle(); #expect(db.count("Positions") == 5); await a.unlock(pin: "123456"); #expect(a.continueWatching.count == 5 && db.count("Positions") == 5)
  }
  @Test func aSaveOnItsWayDoesNotOutliveItsFile() async throws {
    let a = await device(); let v = try await video(a); await a.moveToTrash(v); let gate = Gate(); db.onSave = { _ in _ = await gate.wait() }; a.stopped(v, at: 200, duration: 600); try await wait { gate.count == 1 }; #expect(gate.count == 1)
    db.onSave = nil; let delete = Task { await a.deleteForever(v) }; try await wait { a.tree.items.isEmpty }; gate.release(); await delete.value; try await settle(); #expect(db.count("Positions") == 0 && a.position(of: v) == nil && db.count("Items") == 0)
  }
  /// The other device hasn't refreshed yet, so it still lists the file and may still play it.
  @Test(arguments: [true, false]) func aDeviceThatStillListsTheFileDoesNotBringItsPositionBack(knowsTheRecord: Bool) async throws {
    let a = await device(); let v = try await video(a); let b = await other(); if knowsTheRecord { b.stopped(v, at: 100, duration: 600); try await wait { onServer(v) == 100 } }; #expect(db.count("Positions") == (knowsTheRecord ? 1 : 0))
    await a.moveToTrash(v); await a.deleteForever(v); try await wait { db.count("Positions") == 0 }; for seconds in [200.0, 300] { b.stopped(v, at: seconds, duration: 600); try await settle() }
    await b.refresh(); try await wait { db.count("Positions") == 0 }; #expect(db.count("Positions") == 0 && b.position(of: v) == nil && b.message == nil)
    await b.stopped(v, at: 400, duration: 600).value; for m in [a, b, a, b] { await m.refresh(); #expect(db.count("Positions") == 0 && m.position(of: v) == nil) }
  }
  /// The device that still listed the file stays off, so another one has to clean up.
  @Test func aPositionThatCameBackIsDeletedByAnyDevice() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); await b.stopped(v, at: 100, duration: 600).value; await a.moveToTrash(v); await a.deleteForever(v); #expect(db.count("Positions") == 0)
    await b.stopped(v, at: 200, duration: 600).value; #expect(db.count("Positions") == 1); await a.refresh(); await a.refresh(); #expect(db.count("Positions") == 0 && a.position(of: v) == nil)
  }
  @Test func aDeletionThatFailsIsSentLaterAndNeverStopsTheFiles() async throws {
    let a = await device(); let v = try await video(a); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; await a.moveToTrash(v); db.broken["Positions"] = .networkFailure
    await a.deleteForever(v); #expect(a.message == nil && db.count("Items") == 0 && db.count("Pieces") == 0 && db.count("Positions") == 1); db.broken = [:]; let again = await restarted(); try await wait { db.count("Positions") == 0 }; #expect(db.count("Positions") == 0 && again.tree.items.isEmpty)
  }

  // MARK: A list that has to be read again

  /// Three videos are two pages. The list expires, and then reading it again fails.
  @Test(arguments: [0, 1]) func aStopWhileTheListCannotBeReadAgainIsKept(pagesRead: Int) async throws {
    let a = await device(); var all: [Item] = []; for n in 1...3 { all.append(try await video(a, "\(n).mp4")) }; for v in all { await a.stopped(v, at: 100, duration: 600).value }; await a.refresh()
    var reads = 0; db.onChanges = { zone in try await MainActor.run { if zone == "Items" { reads += 1; if reads == 1 { throw CKError(.changeTokenExpired) }; if reads == 2 + pagesRead { throw CKError(.networkFailure) } } } }
    await a.refresh(); #expect(reads == 2 + pagesRead && a.message != nil && a.tree.items.count == 2 * pagesRead); for v in all { await a.stopped(v, at: 300, duration: 600).value }
    #expect(all.map { a.position(of: $0) } == [300, 300, 300] && all.map(onServer) == [300, 300, 300]); db.onChanges = nil; await a.refresh(); #expect(top(a).count == 3 && a.continueWatching.count == 3)
  }
  @Test func aStopAfterTwoRefreshesExpireTogetherIsKept() async throws {
    let a = await device(); let v = try await video(a); await a.refresh(); let gate = Gate(); var reads = 0
    db.onChanges = { zone in if zone == "Items" { _ = await gate.wait(); try await MainActor.run { reads += 1; throw CKError(reads <= 2 ? .changeTokenExpired : .networkFailure) } } }
    let both = [Task { await a.refresh() }, Task { await a.refresh() }]; try await wait { gate.count == 2 }; #expect(gate.count == 2); gate.release(); gate.release(); try await wait { gate.count == 1 }; await a.stopped(v, at: 300, duration: 600).value; #expect(a.position(of: v) == 300)
    db.onChanges = nil; gate.release(); for refresh in both { await refresh.value }; #expect(onServer(v) == 300 && a.position(of: v) == 300)
  }
  /// This device knows nothing of the deletion yet, so it keeps the stop until every page was read.
  @Test func aFileDeletedBeforeTheListIsReadAgainGoesAwayWithItsPosition() async throws {
    let a = await device(); let v = try await video(a); for n in 1...3 { _ = try await video(a, "\(n).mp4") }; await a.stopped(v, at: 100, duration: 600).value; await a.refresh(); let b = await other(); await b.moveToTrash(v); await b.deleteForever(v); try await wait { db.count("Positions") == 0 }
    var reads = 0; db.onChanges = { zone in try await MainActor.run { if zone == "Items" { reads += 1; if reads == 1 { throw CKError(.changeTokenExpired) }; if reads == 3 { throw CKError(.networkFailure) } } else { throw CKError(.networkFailure) } } }
    await a.refresh(); await a.stopped(v, at: 300, duration: 600).value; #expect(reads == 3 && a.tree.items.count == 2); db.onChanges = nil; await a.refresh(); #expect(top(a) == ["1.mp4", "2.mp4", "3.mp4"] && a.position(of: v) == nil && db.count("Positions") == 0)
    await a.stopped(v, at: 400, duration: 600).value; #expect(a.position(of: v) == nil && db.count("Positions") == 0, "a late stop")
  }

  // MARK: Its own zone and errors

  /// iCloud recreated the zone, or another device did, while this one still has the old record.
  @Test(arguments: [false, true]) func aNewZoneKeepsThePositionOfALiveFile(conflictsThrow: Bool) async throws {
    let a = await device(); let v = try await video(a); let w = try await video(a, "w.mp4"); let b = await other(); a.stopped(v, at: 100, duration: 600); try await wait { onServer(v) == 100 }
    db.removeZone("Positions"); await b.stopped(w, at: 50, duration: 600).value; #expect(onServer(w) == 50 && onServer(v) == nil); db.conflictsThrow = conflictsThrow
    await a.stopped(v, at: 300, duration: 600).value; #expect(a.position(of: v) == 300 && onServer(v) == 300); await b.refresh(); #expect(b.position(of: v) == 300)
  }

  @Test func aVaultWithoutTheZoneKeepsItsListAndGetsOne() async throws {
    let a = await device(); let v = try await video(a); db.removeZone("Positions"); a.lock(); await a.unlock(pin: "123456"); #expect(top(a) == ["v.mp4"] && a.message == nil); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200 && db.hasZone("Positions"))
    db.removeZone("Positions"); await a.refresh(); #expect(top(a) == ["v.mp4"] && a.message == nil && db.count("Pieces") == 1); a.stopped(v, at: 300, duration: 600); try await wait { onServer(v) == 300 }; #expect(onServer(v) == 300)
  }
  @Test(arguments: [CKError.Code.networkFailure, .zoneNotFound, .userDeletedZone, .changeTokenExpired, .quotaExceeded, .notAuthenticated]) func itsErrorsNeverReachTheListOrTheScreen(code: CKError.Code) async throws {
    let a = await device(); let v = try await video(a); let b = await other(); b.stopped(v, at: 100, duration: 600); try await wait { onServer(v) == 100 }; _ = try await a.store.piece(0, of: v); db.broken["Positions"] = code
    await a.refresh(); a.stopped(v, at: 200, duration: 600); try await settle(); #expect(top(a) == ["v.mp4"] && a.message == nil && a.position(of: v) == 200 && a.store.cacheBytes == v.size && onServer(v) == 100)
    db.broken = [:]; await a.refresh(); #expect(onServer(v) == 200 && a.message == nil)
  }
  @Test func anExpiredTokenLoadsThePositionsAgain() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; await b.refresh(); #expect(b.position(of: v) == 200); a.stopped(v, at: 300, duration: 600); try await wait { onServer(v) == 300 }
    var expired = false; db.onChanges = { zone in try await MainActor.run { if zone == "Positions", !expired { expired = true; throw CKError(.changeTokenExpired) } } }; await b.refresh(); #expect(expired && b.position(of: v) == 300 && top(b) == ["v.mp4"] && b.message == nil)
  }
  @Test func theListNeverWaitsForPositions() async throws {
    let a = await device(); let v = try await video(a); a.lock(); let gate = Gate(); db.onChanges = { if $0 == "Positions" { _ = await gate.wait() } }; let unlock = Task { await a.unlock(pin: "123456") }; try await wait { gate.count == 1 }
    #expect(gate.count == 1 && top(a) == ["v.mp4"] && a.activity == nil); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; #expect(onServer(v) == 200, "a save doesn't wait either"); a.lock(); db.onChanges = nil; gate.release(); await unlock.value; #expect(a.phase == .locked && a.continueWatching.isEmpty)
  }

  // MARK: Values

  /// Another device had a wrong clock.
  @Test func aPositionFromTheFutureDoesNotBlockLaterStops() async throws {
    let a = await device(); let v = try await video(a); let future = Date.now + 3600; a.store.positions.save(Position(seconds: 100, duration: 600, saved: future), for: v.id)
    a.playing(true); for seconds in [200.0, 300] { await a.stopped(v, at: seconds, duration: 600).value; #expect(a.position(of: v) == seconds && onServer(v) == seconds) }
    a.playing(false); await a.stopped(v, at: 400, duration: 600).value; #expect(a.position(of: v) == 300, "a paused video keeps the time of its pause")
  }
  @Test(arguments: [Double.nan, .infinity]) func aStopAtAnUnknownTimeKeepsThePosition(seconds: Double) async throws {
    let a = await device(); let v = try await video(a); await a.stopped(v, at: 200, duration: 600).value; await a.stopped(v, at: seconds, duration: 600).value; #expect(a.position(of: v) == 200 && onServer(v) == 200)
  }
  @Test func anUnknownLengthStillContinues() async throws {
    let a = await device(); let v = try await video(a); let b = await other(); a.stopped(v, at: 200, duration: .nan); #expect(a.position(of: v) == 200 && a.continueWatching.isEmpty); try await wait { onServer(v) == 200 }; #expect(db.value("Positions", v.id, "duration") as? Double == 0)
    await b.refresh(); #expect(b.position(of: v) == 200 && b.continueWatching.isEmpty)
  }
  @Test(arguments: [["old": 12.0] as [String: Double], Data("broken".utf8), "text"] as [any Sendable]) func oldLocalDataIsIgnored(old: any Sendable) async throws {
    UserDefaults.standard.set(old, forKey: "positions"); let a = await device(); let v = try await video(a); #expect(a.position(of: v) == nil); a.stopped(v, at: 200, duration: 600); try await wait { onServer(v) == 200 }; #expect(a.position(of: v) == 200 && onServer(v) == 200)
  }
  @Test func aNewFileThatTheListMissesKeepsItsPosition() async throws {
    let a = await device(); _ = try await video(a, "old.mp4"); await a.refresh(); let b = await other(); let gate = Gate(); db.onPage = { _ = await gate.wait() }; let refresh = Task { try await a.store.refresh() }; try await wait { gate.count == 1 }
    db.onPage = nil; let v = try await video(b, "new.mp4"); await b.stopped(v, at: 200, duration: 600).value; await a.store.positions.refresh(); #expect(a.store.positions.all[v.id] != nil); gate.release(); try await refresh.value; await a.store.positions.send(); #expect(onServer(v) == 200)
  }
}
