@preconcurrency import CloudKit
import Foundation
import Observation

/// Where each video and recording stopped, on this device and in iCloud, by the ID of its file.
/// Has its own zone and keeps its errors to itself, so the file list never waits for it or fails with it.
/// Knows no names, so a lock changes nothing here and a save on its way still arrives.
@Observable final class Positions {
    private struct Entry: Codable, Equatable {
        /// Nil once the file is deleted forever, so that a late save can't bring the position back.
        var position: Position?
        var isSent = false
    }

    /// Every change writes all of them to disk, so change many with `update`.
    private var entries: [String: Entry] { didSet { defaults.set(try? JSONEncoder().encode(entries), forKey: "positions") } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let database: CKDatabase
    @ObservationIgnored private let zone = CKRecordZone(zoneName: "Positions")
    @ObservationIgnored private let fields = ["seconds", "duration", "saved"]
    /// As the server last sent them. A save based on an older one is refused.
    @ObservationIgnored private var records: [String: CKRecord] = [:]
    @ObservationIgnored private var token: CKServerChangeToken?
    @ObservationIgnored private var sending: Task<Void, Never>?

    init(database: CKDatabase, defaults: UserDefaults = .standard) {
        (self.database, self.defaults) = (database, defaults)
        let data = defaults.data(forKey: "positions")
        entries = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    var all: [String: Position] { entries.compactMapValues(\.position) }

    /// Every ID in here, with those of deleted files.
    var ids: Set<String> { Set(entries.keys) }

    /// Only on this device until the next `send`.
    func save(_ position: Position, for id: String) {
        if let known = entries[id] {
            guard let old = known.position, old.saved <= position.saved else { return }
        }
        entries[id] = Entry(position: position)
    }

    /// Only on this device until the next `send`.
    func delete(_ id: String) { entries[id] = Entry() }

    /// Call after the whole list was read, with the IDs from before that. A newer position can belong to a file that the list misses.
    func removeDeleted(_ ids: Set<String>, listed: Tree) {
        update { entries in
            for id in ids {
                guard let entry = entries[id] else { continue }
                if entry.position == nil {
                    if entry.isSent { entries[id] = nil }
                } else if listed.items[id] == nil {
                    entries[id] = Entry()  // deleted on the server too, because a save from here may have come after the file's deletion
                }
            }
        }
    }

    /// One write for all changes, and none if everything stays the same.
    private func update(_ change: (inout [String: Entry]) -> Void) {
        var new = entries
        change(&new)
        if new != entries { entries = new }
    }

    func refresh() async {
        do { try await fetch() } catch let error as CKError where error.code == .changeTokenExpired {
            (records, token) = ([:], nil)
            try? await fetch()
        } catch {}  // tried again at the next refresh, and `send` creates a missing zone
        await send()
    }

    private func fetch() async throws {
        var more = true
        while more {
            let since = token
            let page = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: since, desiredKeys: fields, resultsLimit: nil)
            guard since == token else { return }  // another refresh was faster
            update { entries in
                for deletion in page.deletions { deletedOnServer(deletion.recordID.recordName, in: &entries) }
                for result in page.modificationResultsByID.values { if let change = try? result.get() { take(change.record, into: &entries) } }
            }
            token = page.changeToken
            more = page.moreComing
        }
    }

    /// Returns when everything saved before this call was sent or has failed. What failed goes with the next one.
    func send() async {
        let earlier = sending
        let next = Task {
            await earlier?.value
            await sendUnsent()
        }
        sending = next
        await next.value
    }

    private func sendUnsent() async {
        // Another round after a conflict, a missing zone, or a newer position in the meantime.
        for _ in 0..<5 {
            let unsent = Array(entries.filter { !$0.value.isSent }.prefix(200))  // well under CloudKit's own cap for a request
            guard !unsent.isEmpty else { return }
            do { try await send(unsent) } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                (records, token) = ([:], nil)
                do { _ = try await database.save(zone) } catch { return }
            } catch { return }
        }
    }

    private func send(_ unsent: [(key: String, value: Entry)]) async throws {
        let results = try await results(
            saving: unsent.compactMap { id, entry in entry.position.map { record(id, $0) } },
            deleting: unsent.filter { $0.value.position == nil }.map { recordID($0.key) })
        var refused: [CKRecord.ID] = []
        var problem: (any Error)?
        update { entries in
            for (id, sent) in unsent {
                guard let result = results[recordID(id)] else { continue }
                do {
                    guard let record = try result.get() else {
                        if sent.position == nil { deletedOnServer(id, in: &entries) } else { refused.append(recordID(id)) }
                        continue
                    }
                    records[id] = record
                    if entries[id]?.position == sent.position { entries[id]?.isSent = true }
                } catch let error as CKError where error.code == .serverRecordChanged {
                    refused.append(recordID(id))
                } catch let error as CKError where error.code == .unknownItem {
                    missingOnServer(id, in: &entries)
                } catch let error as CKError where error.code == .batchRequestFailed {  // only because of another one, so the next round sends it
                } catch { problem = error }
            }
        }
        if !refused.isEmpty {
            let current = try await database.records(for: refused, desiredKeys: fields)
            update { entries in
                for (recordID, result) in current {
                    do { take(try result.get(), into: &entries) } catch let error as CKError where error.code == .unknownItem {
                        missingOnServer(recordID.recordName, in: &entries)
                    } catch { problem = error }
                }
            }
        }
        if let problem { throw problem }
    }

    /// The saved records, and nil for a deleted one or one that was saved without a copy in the reply.
    private func results(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> [CKRecord.ID: Result<CKRecord?, any Error>] {
        do {
            let results = try await database.modifyRecords(saving: saving, deleting: deleting, savePolicy: .ifServerRecordUnchanged, atomically: false)
            return results.saveResults.mapValues { $0.map { $0 } }.merging(results.deleteResults.mapValues { $0.map { nil } }) { $1 }
        } catch let error as CKError where error.code == .partialFailure {
            guard let errors = error.partialErrorsByItemID else { throw error }
            return (saving.map(\.recordID) + deleting).reduce(into: [:]) { results, id in
                results[id] = errors[id].map { .failure($0) } ?? .success(nil)
            }
        }
    }

    private func recordID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: id, zoneID: zone.zoneID) }

    private func record(_ id: String, _ position: Position) -> CKRecord {
        let record = records[id]?.copy() as? CKRecord ?? CKRecord(recordType: "Position", recordID: recordID(id))
        record.encryptedValues["seconds"] = position.seconds
        record.encryptedValues["duration"] = position.duration
        record.encryptedValues["saved"] = position.saved
        return record
    }

    /// The newer position wins.
    private func take(_ record: CKRecord, into entries: inout [String: Entry]) {
        let id = record.recordID.recordName
        records[id] = record
        guard let seconds = record.encryptedValues["seconds"] as? Double, let duration = record.encryptedValues["duration"] as? Double,
            let saved = record.encryptedValues["saved"] as? Date
        else { return }
        if let known = entries[id] {
            guard let old = known.position else {
                entries[id] = Entry()  // the file is deleted, but another device saved its position again
                return
            }
            guard old.saved <= saved else { return }
        }
        entries[id] = Entry(position: Position(seconds: seconds, duration: duration, saved: saved), isSent: true)
    }

    /// The file can still exist, because the zone may be new. So the position is sent again as a new record.
    /// If the file is gone, `removeDeleted` deletes that one too.
    private func missingOnServer(_ id: String, in entries: inout [String: Entry]) {
        records[id] = nil
        if entries[id]?.position == nil { entries[id]?.isSent = true }
    }

    /// Only deleting a file forever deletes its position.
    private func deletedOnServer(_ id: String, in entries: inout [String: Entry]) {
        records[id] = nil
        if entries[id] != nil { entries[id] = Entry(isSent: true) }
    }
}
