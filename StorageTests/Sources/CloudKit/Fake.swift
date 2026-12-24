import Foundation
// Stand-in built from Apple's documented signatures. Partially fetched records carry only the requested keys.
public protocol CKRecordKeyValueSetting: AnyObject { subscript(key: String) -> Any? { get set } }
public final class CKAsset: @unchecked Sendable { public let fileURL: URL?; public init(fileURL: URL) { self.fileURL = fileURL } }
public final class CKRecordZone: @unchecked Sendable { public struct ID: Hashable, Sendable { let n: String }; public let zoneID: ID; public init(zoneName: String) { zoneID = ID(n: zoneName) } }
public final class CKServerChangeToken: NSObject, @unchecked Sendable { let v: Int; init(_ v: Int) { self.v = v } }
public struct CKError: Error { public enum Code: Sendable { case serverRecordChanged, unknownItem, notAuthenticated, quotaExceeded, networkUnavailable, networkFailure, zoneNotFound, userDeletedZone, changeTokenExpired, serviceUnavailable, requestRateLimited, zoneBusy, serverResponseLost, batchRequestFailed, partialFailure }; public let code: Code; public var retryAfterSeconds: Double?; public var partialErrorsByItemID: [AnyHashable: any Error]?; public init(_ c: Code, retryAfter: Double? = nil) { code = c; retryAfterSeconds = retryAfter } }
public final class CKRecord: @unchecked Sendable {
  public typealias FieldKey = String
  public struct ID: Hashable, Sendable { public let recordName: String; public let zoneID: CKRecordZone.ID; public init(recordName: String, zoneID: CKRecordZone.ID) { self.recordName = recordName; self.zoneID = zoneID } }
  public final class Enc: CKRecordKeyValueSetting { unowned let r: CKRecord; init(_ r: CKRecord) { self.r = r }; public subscript(k: String) -> Any? { get { r.v["e." + k] } set { r.v["e." + k] = newValue; r.changed.insert("e." + k) } } }
  public let recordID: ID; public var creationDate: Date?; var v: [String: Any] = [:]; var changed: Set<String> = []; var tag = 0
  public init(recordType: String, recordID: ID) { self.recordID = recordID }
  public subscript<T>(k: String) -> T? { get { v[k] as? T } set { v[k] = newValue; changed.insert(k) } }
  public subscript(k: String) -> Any? { get { v[k] } set { v[k] = newValue; changed.insert(k) } }
  public var encryptedValues: Enc { Enc(self) }
  public func copy() -> Any { let c = CKRecord(recordType: "", recordID: recordID); (c.v, c.changed, c.tag, c.creationDate) = (v, changed, tag, creationDate); return c }
}
public enum CKModifyRecordsOperation { public enum RecordSavePolicy: Sendable { case ifServerRecordUnchanged, changedKeys, allKeys } }
public final class CKContainer { public static func `default`() -> CKContainer { CKContainer() }; public let privateCloudDatabase = CKDatabase() }
public final class CKDatabase: @unchecked Sendable {
  public enum RecordZoneChange { public struct Modification: Sendable { public let record: CKRecord }; public struct Deletion: Sendable { public let recordID: CKRecord.ID } }
  let q = NSLock(); var zones: Set<CKRecordZone.ID> = []; var rec: [CKRecord.ID: (CKRecord, Int)] = [:]; var gone: [(CKRecord.ID, Int)] = []; var clock = 0
  public var failNext: CKError.Code?; public var delay: Duration = .zero; public var cut = false; public var staged: [URL] = []; public var pageSize = 2; public var failSaving: String?; public var loseReply = false; public var reads = 0; public var onDelete: (@Sendable () async -> Void)?; public var thumbCalls = 0
  public func count(_ zone: String) -> Int { q.withLock { rec.keys.filter { $0.zoneID.n == zone }.count } }
  public func names(_ zone: String) -> [String] { q.withLock { rec.keys.filter { $0.zoneID.n == zone }.map(\.recordName).sorted() } }
  public init() {}
  func enter() async throws { try await Task.sleep(for: delay); if let f = q.withLock({ let f = failNext; failNext = nil; return f }) { throw CKError(f) } }
  /// Errors for everything in a zone, and a wait or an error before its changes are read. Both take the name of the zone.
  public var broken: [String: CKError.Code] = [:]; public var onChanges: (@Sendable (String) async throws -> Void)?
  func check(_ zone: CKRecordZone.ID?) throws { if offline { throw CKError(.networkUnavailable) }; if let zone, let code = q.withLock({ broken[zone.n] }) { throw CKError(code) } }
  public func value(_ zone: String, _ name: String, _ key: String) -> Any? { q.withLock { rec.values.first { $0.0.recordID.zoneID.n == zone && $0.0.recordID.recordName == name }?.0.v["e." + key] } }
  /// The names of all records that arrived in a save request.
  public var sent: [String] = []
  public func removePiece(ending end: String) { q.withLock { rec = rec.filter { !($0.key.zoneID.n == "Pieces" && $0.key.recordName.hasSuffix(end)) } } }
  /// Puts another content under a name that is about to be saved, as an older request would.
  public func putPiece(like name: String, _ text: String) { q.withLock { guard let old = rec.values.first(where: { $0.0.recordID.zoneID.n == "Pieces" })?.0 else { return }; let new = CKRecord(recordType: "Piece", recordID: CKRecord.ID(recordName: name, zoneID: old.recordID.zoneID)); let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); try? Data(text.utf8).write(to: url); new["file"] = CKAsset(fileURL: url); new.encryptedValues["digest"] = Data(text.utf8); new.tag = 1; rec[new.recordID] = (new, clock) } }
  public func hasZone(_ name: String) -> Bool { q.withLock { zones.contains { $0.n == name } } }
  public func removeZone(_ name: String) { q.withLock { zones = zones.filter { $0.n != name }; rec = rec.filter { $0.key.zoneID.n != name }; gone.removeAll { $0.0.zoneID.n == name } } }
  public func save(_ z: CKRecordZone) async throws -> CKRecordZone { try check(z.zoneID); q.withLock { _ = zones.insert(z.zoneID) }; return z }
  public func recordZoneChanges(inZoneWith: CKRecordZone.ID, since: CKServerChangeToken?, desiredKeys: [String]?, resultsLimit: Int?) async throws -> (modificationResultsByID: [CKRecord.ID: Result<RecordZoneChange.Modification, any Error>], deletions: [RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool) {
    if let h = onChanges { try await h(inZoneWith.n) }; try await enter(); try check(inZoneWith); let result = try q.withLock { () -> (modificationResultsByID: [CKRecord.ID: Result<RecordZoneChange.Modification, any Error>], deletions: [RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool) in guard zones.contains(inZoneWith) else { throw CKError(.zoneNotFound) }
      let s = since?.v ?? 0; let all = rec.values.filter { $0.1 > s && $0.0.recordID.zoneID == inZoneWith }.sorted { $0.1 < $1.1 }; let page = all.prefix(pageSize); let more = all.count > page.count
      let t = more ? page.last!.1 : clock
      let m = page.map { r, _ -> (CKRecord.ID, Result<RecordZoneChange.Modification, any Error>) in let c = r.copy() as! CKRecord; c.v = c.v.filter { k, _ in desiredKeys!.contains(k.replacingOccurrences(of: "e.", with: "")) }; return (r.recordID, .success(.init(record: c))) }
      return (Dictionary(uniqueKeysWithValues: m), gone.filter { $0.1 > s && $0.1 <= t && $0.0.zoneID == inZoneWith }.map { .init(recordID: $0.0) }, CKServerChangeToken(t), more) }; if let h = onPage { await h() }; return result }
  /// Runs after a page of the list is read and before it arrives, so that a test can change something in between.
  public var onPage: (@Sendable () async -> Void)?
  public func modifyRecords(saving: [CKRecord], deleting: [CKRecord.ID], savePolicy: CKModifyRecordsOperation.RecordSavePolicy, atomically: Bool) async throws -> (saveResults: [CKRecord.ID: Result<CKRecord, any Error>], deleteResults: [CKRecord.ID: Result<Void, any Error>]) {
    q.withLock { if !saving.isEmpty { saveTimes.append(.now); sent += saving.map(\.recordID.recordName) } }; try await enter(); if let r = saving.first, let h = onSave { await h(r.recordID.recordName) }; try check(saving.first?.recordID.zoneID ?? deleting.first?.zoneID); if !saving.isEmpty, !failSaves.isEmpty { throw failSaves.removeFirst() }; if !deleting.isEmpty, let h = onDelete { onDelete = nil; await h() }; let out = try q.withLock { () -> (saveResults: [CKRecord.ID: Result<CKRecord, any Error>], deleteResults: [CKRecord.ID: Result<Void, any Error>]) in var s: [CKRecord.ID: Result<CKRecord, any Error>] = [:]; var d: [CKRecord.ID: Result<Void, any Error>] = [:]
      for r in saving { guard zones.contains(r.recordID.zoneID) else { throw CKError(.zoneNotFound) }; if let f = failSaving, r.recordID.recordName.hasSuffix(f) { failSaving = nil; throw CKError(.networkFailure) }; let old = rec[r.recordID]?.0
        if old == nil, r.tag != 0 { s[r.recordID] = .failure(CKError(.unknownItem)); continue }
        if let old, old.tag != r.tag { s[r.recordID] = .failure(CKError(.serverRecordChanged)); continue }
        clock += 1; let n = (old?.copy() as? CKRecord) ?? CKRecord(recordType: "", recordID: r.recordID); for k in r.changed { n.v[k] = r.v[k] }
        if let a = n.v["file"] as? CKAsset, r.changed.contains("file") { n.v["file"] = try Data(contentsOf: a.fileURL!) }
        n.tag = clock; n.changed = []; n.creationDate = n.creationDate ?? .now; rec[r.recordID] = (n, clock); s[r.recordID] = .success(n.copy() as! CKRecord) }
      for i in deleting { guard zones.contains(i.zoneID) else { throw CKError(.zoneNotFound) }; clock += 1; if rec.removeValue(forKey: i) != nil { gone.append((i, clock)); d[i] = .success(()) } else { d[i] = .failure(CKError(.unknownItem)) } }
      return (s, d) }; if losePieceReply, saving.first?.recordID.zoneID.n == "Pieces" { losePieceReply = false; throw CKError(.serverResponseLost) }
    if conflictsThrow, out.saveResults.values.contains(where: { if case .failure = $0 { true } else { false } }) { var e = CKError(.partialFailure); e.partialErrorsByItemID = Dictionary(uniqueKeysWithValues: saving.enumerated().map { ($1.recordID, $0 == 0 ? CKError(.serverRecordChanged) : CKError(.batchRequestFailed)) }); throw e }
    if loseReply, saving.first?.recordID.zoneID.n == "Items" { loseReply = false; throw CKError(.networkFailure) }; if let r = saving.first, let h = onReply { await h(r.recordID.recordName) }; return out }
  /// Runs after a save, before its reply arrives.
  public var onReply: (@Sendable (String) async -> Void)?
  public func records(for ids: [CKRecord.ID], desiredKeys: [String]? = nil) async throws -> [CKRecord.ID: Result<CKRecord, any Error>] { try await enter(); try check(ids.first?.zoneID); return q.withLock { thumbCalls += 1; return Dictionary(uniqueKeysWithValues: ids.map { i in (i, rec[i].map { .success($0.0.copy() as! CKRecord) } ?? .failure(CKError(.unknownItem))) }) } }
  /// Errors for the next saves, in order. `conflictsThrow` reports a refused batch as one thrown error that names the first record and marks the rest as failed with it.
  public var failSaves: [CKError] = []; public var losePieceReply = false; public var conflictsThrow = false; public var saveTimes: [ContinuousClock.Instant] = []
  public var asked: [String] = []; public var offline = false; public var busiest = 0; var busy = 0; public var failReads: Set<String> = []
  /// Run in the middle of each save or read with the first record name, so that a test can hold it, and let it finish even after a cancel.
  public var onSave: (@Sendable (String) async -> Void)?; public var onRead: (@Sendable (String) async throws -> Void)?
  public func record(for i: CKRecord.ID) async throws -> CKRecord { q.withLock { asked.append(i.recordName); busy += 1; busiest = max(busiest, busy) }; defer { q.withLock { busy -= 1 } }; try await enter(); if let h = onRead { try await h(i.recordName) }; if offline { throw CKError(.networkUnavailable) }; if q.withLock({ failReads.remove(i.recordName) != nil }) { throw CKError(.networkFailure) }; return try q.withLock { reads += 1; guard let r = rec[i]?.0 else { throw CKError(.unknownItem) }; let c = r.copy() as! CKRecord
      if let d = r.v["file"] as? Data { let u = FileManager.default.temporaryDirectory.appending(path: "ck-" + UUID().uuidString); try (cut ? d.dropLast() : d).write(to: u); staged.append(u); c.v["file"] = CKAsset(fileURL: u) }; return c } }
}
