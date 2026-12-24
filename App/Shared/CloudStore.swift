@preconcurrency import CloudKit
import CryptoKit
import Foundation
import Observation

enum VaultError: LocalizedError {
    case damaged(String)
    case changedElsewhere
    case cloud(String)

    var errorDescription: String? {
        switch self {
        case .damaged(let name): "“\(name)” didn’t download completely. Try again."
        case .changedElsewhere: "This item was changed on another device. The list is now up to date, so try again."
        case .cloud(let message): message
        }
    }

    init(_ error: any Error) {
        if let error = error as? VaultError {
            self = error
            return
        }
        guard let code = (error as? CKError)?.code else {
            self = .cloud(error.localizedDescription)
            return
        }
        self =
            switch code {
            case .serverRecordChanged, .unknownItem: .changedElsewhere
            case .notAuthenticated: .cloud("Sign in to iCloud in Settings, and allow this app to use iCloud.")
            case .quotaExceeded: .cloud("Your iCloud storage is full.")
            case .networkUnavailable, .networkFailure: .cloud("iCloud can’t be reached. Check your connection.")
            default: .cloud(error.localizedDescription)
            }
    }
}

/// Reads and writes the user's private CloudKit database. On disk it keeps the IDs of unfinished uploads and an encrypted cache.
@Observable final class CloudStore {
    private(set) var tree = Tree()
    /// False from a new start of the list until every page was read. A file can be missing from `tree` until then.
    private(set) var isComplete = false
    private let database: CKDatabase
    private let zone = CKRecordZone(zoneName: "Items")
    private var records: [String: CKRecord] = [:]
    private var token: CKServerChangeToken?
    /// Changes on every lock.
    private var generation = 0
    /// Changes when the list starts over, so that an older page can't write into the new one.
    private var listing = 0
    private var isLocked = true

    /// File contents sit in their own zone, so listing the vault never has to walk through them.
    private let pieceZone = CKRecordZone(zoneName: "Pieces")
    private let pieceSize: Int64
    // MARK: Cache state

    private struct PieceID: Hashable {
        let item: String
        let index: Int
    }

    private struct Cached {
        /// Names the file, and tells this download from an earlier one of the same piece.
        let number: Int
        let size: Int
        let task: Task<URL, any Error>
        var used: Int
        /// The finished file. Nil while the piece is still loading.
        var file: URL?
    }

    private let folder: URL
    /// How many pieces the cache holds, and how many of those may lie ahead. The rest is for skipping back.
    private let kept: Int, ahead: Int
    @ObservationIgnored private var cache: [PieceID: Cached] = [:]
    /// The space that finished pieces use.
    private(set) var cacheBytes: Int64 = 0
    @ObservationIgnored private var cacheFolder: OpenFiles?
    /// Lives only in memory, so files left by an earlier launch can't be read.
    private let cacheKey = SymmetricKey(size: .bits256)
    /// The last pieces read, already decrypted, because a player asks for many small parts of the same piece.
    @ObservationIgnored private var recent: [(id: PieceID, data: Data)] = []
    @ObservationIgnored private var lastRead: (item: Item, index: Int, ahead: Int)? { didSet { followLoading() } }
    @ObservationIgnored private var uses = 0
    @ObservationIgnored private var loading = 0 { didSet { followLoading() } }
    /// Pieces of an open file are on their way. False while it waits for a connection or for space.
    private(set) var isLoadingAhead = false
    private var isWaitingToRetry = false
    var retryDelay = Duration.seconds(5)
    /// About 15 minutes of waiting for each batch.
    var uploadTries = 20
    /// Loads less ahead on cellular data, a personal hotspot, or in Low Data Mode.
    var isMetered = false { didSet { readAhead() } }
    /// Free space on the device, with what the system can clear. Loading ahead leaves 5 GB of it.
    @ObservationIgnored var freeSpace: () -> Int64 = {
        let values = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }
    /// How long a reading of the free space counts, because reading it holds up the main thread.
    var spaceAge = Duration.seconds(5)
    /// The last reading, and the space that the cache used then.
    @ObservationIgnored private var space: (read: ContinuousClock.Instant, free: Int64, cached: Int64)?
    var piecesKept: Int { cache.count }
    private var uploading: Set<String> = []
    /// How long the pieces of a failed upload wait in iCloud for the same file, in seconds.
    var keepsUnfinished: TimeInterval = 7 * 24 * 60 * 60
    /// The names in each folder, in lowercase, while an import runs. A lock empties `tree`, and the import must still avoid them.
    /// None is removed before the import ends, whatever a refresh or a rename does. At worst, a file gets a number that it didn't need.
    @ObservationIgnored private var remembered: [String: Set<String>]?
    /// False if the import began without the whole list. The first listing completes `remembered` then.
    @ObservationIgnored private var remembersAll = false
    /// The names in each folder, in lowercase, that saves on their way have chosen. They aren't in `tree` yet.
    @ObservationIgnored private var saving: [String: Set<String>] = [:]
    /// The IDs of what was deleted forever. A late reply must not bring it back. An ID is never used again, so they stay.
    @ObservationIgnored private var deleted: Set<String> = []
    let positions: Positions

    init(
        database: CKDatabase = CKContainer.default().privateCloudDatabase, folder: URL = .temporaryDirectory.appending(path: "Vault"),
        pieceSize: Int64 = 4 << 20, kept: Int = 2560, ahead: Int = 2304
    ) {  // 10 GB kept, 9 GB of it ahead
        self.database = database
        positions = Positions(database: database)
        self.folder = folder
        self.pieceSize = pieceSize
        (self.kept, self.ahead) = (kept, ahead)
        try? OpenFiles.removeLeftovers(in: folder)  // unreadable without their key
    }

    /// Drops all names, records and decrypted data from memory, and stops loading. Work still in flight can no longer write into them.
    /// Only a running import keeps the names that it has to avoid.
    /// Finished pieces stay, because they are encrypted and a piece never changes.
    func forget() {
        generation += 1
        isLocked = true
        startOver()
        (recent, lastRead) = ([], nil)
        for (id, piece) in cache where piece.file == nil { discard(id) }
    }

    func unlock() { isLocked = false }

    /// The next refresh reads the whole list again. Playback goes on.
    private func startOver() {
        listing += 1
        (tree, records, token, isComplete) = (Tree(), [:], nil, false)
    }

    /// Deletes every cached piece. Loading ahead starts again with the next read.
    func clearCache() {
        (recent, lastRead) = ([], nil)
        for id in cache.keys { discard(id) }
    }

    /// `cleansUp` also deletes what cancelled uploads left behind. That takes time after the last page, and the list can get old meanwhile.
    func refresh(cleansUp: Bool = true) async throws(VaultError) {
        let mine = listing
        // Picked before the list is read. The list can miss an upload that was still running then.
        let abandoned = Self.pendingUploads.filter { !uploading.contains($0.key) }
        // These can carry on and get listed while the cleanup runs, so it must not touch them, whatever their state is by then.
        let uploads = Self.unfinishedUploads
        let resumable = Set(abandoned.keys.filter { isUnfinished($0, uploads[$0]) })
        let positioned = positions.ids
        do {
            var more = true
            while more {
                let since = token
                let page = try await database.recordZoneChanges(
                    inZoneWith: zone.zoneID, since: since, desiredKeys: ["name", "parent", "isFolder", "size", "pieceSize", "trashed", "info", "favorited"],
                    resultsLimit: nil)
                guard mine == listing else { return }  // a lock, or the list started over
                // A refresh alongside this one got further. This page may be the newer one, so read on from there.
                guard since == token else { continue }
                for result in page.modificationResultsByID.values { keep(try result.get().record) }
                for deletion in page.deletions { drop(deletion.recordID.recordName) }
                token = page.changeToken
                more = page.moreComing
            }
            isComplete = true
            positions.removeDeleted(positioned, listed: tree)
            if cleansUp { await remove(abandoned, except: resumable) }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            guard mine == listing else { return }
            startOver()
            let new = listing
            clearCache()  // the files that the pieces belong to are gone
            do {
                _ = try await database.save(pieceZone)
                _ = try await database.save(zone)
            } catch { throw VaultError(error) }
            if new == listing, token == nil { isComplete = true }  // nothing is in a new zone
        } catch let error as CKError where error.code == .changeTokenExpired {
            guard mine == listing, token != nil else { return }
            startOver()
            try await refresh(cleansUp: cleansUp)
        } catch { throw VaultError(error) }
    }

    func addFolder(named name: String, in folder: String) async throws(VaultError) {
        try await withFreeName(name, in: folder) { free async throws(VaultError) in
            let record = newRecord(named: free, in: folder)
            record["isFolder"] = Int64(1)
            try await save(record)
        }
    }

    /// Adds a folder of an import, and returns its ID. Waits and retries like `addFile`.
    func addFolder(named name: String, in folder: String, waiting: @escaping () -> Void) async throws(VaultError) -> String {
        let record = newRecord(named: name, in: folder)
        record["isFolder"] = Int64(1)
        do { try await list(record, named: name, in: folder, waiting: waiting) } catch { throw VaultError(error) }
        return record.recordID.recordName
    }

    /// Uploads the contents first and the listing last, so a file only appears once it is complete.
    /// `file` must not change until this returns. `scratch` holds one batch of pieces at a time.
    /// Waits and carries on when the connection drops or iCloud is busy, and calls `waiting` each time.
    /// A cancel stops it before the next batch or during a wait, and leaves the pieces to the cleanup after a refresh.
    /// After any other failure, adding the same file again carries on from the pieces that arrived.
    func addFile(
        _ file: URL, named name: String, in folder: String, thumbnail: Data?, info: MediaInfo?, scratch: URL, waiting: @escaping () -> Void = {},
        progress: (Double) -> Void
    )
        async throws(VaultError)
    {
        var id = UUID().uuidString
        uploading.insert(id)
        defer { uploading.remove(id) }
        var arrived = 0
        var checking: String?
        do {
            let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            let pieces = Pieces(fileSize: size, pieceSize: pieceSize)
            var digests: [Data] = []
            for old in unfinished(size: size) {
                checking = old
                let known = try await retrying(waiting: waiting) { try await self.digests(old, count: pieces.count) }
                let same = try await Self.matching(known, in: file, pieces)
                let listing = try await retrying(waiting: waiting) { () async throws -> CKRecord? in
                    do { return try await database.record(for: CKRecord.ID(recordName: old, zoneID: zone.zoneID)) } catch let error as CKError
                        where error.code == .unknownItem
                    { return nil }
                }
                checking = nil
                if listing != nil {
                    // It did arrive, and can be in another folder or deleted by now. This file gets a listing of its own.
                    (Self.pendingUploads[old], Self.unfinishedUploads[old]) = (nil, nil)
                    continue
                }
                guard let same, isUnfinished(old, Self.unfinishedUploads[old]), !uploading.contains(old) else { continue }
                uploading.remove(id)
                uploading.insert(old)
                (id, digests, arrived) = (old, same, same.count)
                break
            }
            let isResumed = arrived > 0
            Self.pendingUploads[id] = pieces.count
            // One batch isn't worth it.
            if pieces.count > 4 { Self.unfinishedUploads[id] = Unfinished(size: size, pieceSize: pieceSize, date: .now) }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(min(Int64(arrived) * pieceSize, size)))
            if isResumed { progress(Double(arrived) / Double(pieces.count)) }
            let ids = pieceIDs(id, count: pieces.count)
            for start in stride(from: arrived, to: pieces.count, by: 4) {
                try Task.checkCancellation()
                try checkDeleted(id, in: folder)
                let batch = start..<min(start + 4, pieces.count)
                let files = batch.map { scratch.appending(path: "\($0).piece") }
                defer { for file in files { try? FileManager.default.removeItem(at: file) } }
                let saving = try zip(batch, files).map { index, url in
                    guard let data = try handle.read(upToCount: pieces.length(index)), data.count == pieces.length(index) else {
                        throw VaultError.cloud("The file couldn’t be read completely.")
                    }
                    try data.write(to: url)
                    let piece = CKRecord(recordType: "Piece", recordID: ids[index])
                    piece["file"] = CKAsset(fileURL: url)
                    digests.append(Data(SHA256.hash(data: data)))
                    piece.encryptedValues["digest"] = digests[index]
                    return piece
                }
                _ = try await upload(saving, waiting: waiting)
                arrived = batch.upperBound
                progress(Double(arrived) / Double(pieces.count))
            }
            if isResumed {
                // A request from the first try can have arrived late, with pieces from before the file changed.
                let known = try await retrying(waiting: waiting) { [id] in try await self.digests(id, count: pieces.count) }
                guard known == digests else {
                    Self.unfinishedUploads[id] = nil
                    throw VaultError.cloud("It changed since the first try. Add it again.")
                }
            }
            let record = newRecord(id, named: name, in: folder)
            record["size"] = size
            record["pieceSize"] = pieceSize
            if let thumbnail { record.encryptedValues["thumbnail"] = thumbnail }
            if let info { record.encryptedValues["info"] = try JSONEncoder().encode(info) }
            try await list(record, named: name, in: folder, waiting: waiting)
        } catch {
            if Task.isCancelled, let checking { Self.unfinishedUploads[checking] = nil }
            if Task.isCancelled || arrived == 0 || deleted.contains(id) || deleted.contains(folder) { Self.unfinishedUploads[id] = nil }
            Self.unfinishedUploads[id]?.date = .now
            let error = VaultError(error)
            guard arrived > 0, Self.unfinishedUploads[id] != nil else { throw error }
            throw .cloud("\(error.localizedDescription) Add it again within 7 days to carry on from where it stopped.")
        }
    }

    /// The failed uploads of files with this size, latest first.
    private func unfinished(size: Int64) -> [String] {
        Self.unfinishedUploads.filter {
            isUnfinished($0.key, $0.value) && !uploading.contains($0.key) && $0.value.size == size && $0.value.pieceSize == pieceSize
        }
        .sorted { $0.value.date > $1.value.date }.map(\.key)
    }

    private func isUnfinished(_ id: String, _ upload: Unfinished?) -> Bool {
        guard let upload else { return false }
        return Date.now.timeIntervalSince(upload.date) < keepsUnfinished && !deleted.contains(id)
    }

    /// The checksums of the pieces in iCloud, with nil for a missing one.
    private func digests(_ id: String, count: Int) async throws -> [Data?] {
        let ids = pieceIDs(id, count: count)
        var found: [Data?] = []
        for start in stride(from: 0, to: count, by: 200) {
            let batch = ids[start..<min(start + 200, count)]
            let results = try await database.records(for: Array(batch), desiredKeys: ["digest"])
            for id in batch {
                do { found.append(try results[id]?.get().encryptedValues["digest"] as? Data) } catch let error as CKError where error.code == .unknownItem {
                    found.append(nil)
                }
            }
        }
        return found
    }

    /// The checksums of the first pieces, if exactly those are in iCloud and every one matches the file. Nil otherwise.
    @concurrent private nonisolated static func matching(_ known: [Data?], in file: URL, _ pieces: Pieces) async throws -> [Data]? {
        let first = known.prefix { $0 != nil }.compactMap(\.self)
        guard !first.isEmpty, known.dropFirst(first.count).allSatisfy({ $0 == nil }) else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        for (index, digest) in first.enumerated() {
            try Task.checkCancellation()
            await Task.yield()  // Apple's systems free what was read only when the task pauses
            guard let data = try handle.read(upToCount: pieces.length(index)), Data(SHA256.hash(data: data)) == digest else { return nil }
        }
        return first
    }

    /// Saves the listing of an imported file or folder under a free name. It has its own task, because a cancel must not stop it halfway:
    /// a listing can arrive without a reply, and its pieces have to stay then.
    private func list(_ record: CKRecord, named name: String, in folder: String, waiting: @escaping () -> Void) async throws {
        if !remembersAll {
            try await remember(isComplete ? tree : wholeList(waiting: waiting))
            remembersAll = true
        }
        try Task.checkCancellation()
        try await withFreeName(name, in: folder, forImport: true) { free in
            record.encryptedValues["name"] = free
            try await Task {
                let id = record.recordID.recordName
                var saved: CKRecord?
                do {
                    saved = try await upload([record], waiting: waiting).first
                    try checkDeleted(id, in: folder)
                } catch {
                    guard deleted.contains(id) || deleted.contains(folder) else { throw error }
                    // The listing can have arrived all the same, and the owner can have moved it out of the folder since then.
                    // If iCloud can't tell, the upload stays pending, and the next refresh shows the file or cleans up its pieces.
                    saved = try await retrying(waiting: waiting) { try await listed(record.recordID) }
                    if saved == nil {
                        drop(id)
                        throw error
                    }
                }
                (Self.pendingUploads[id], Self.unfinishedUploads[id]) = (nil, nil)
                // Only the confirmation got lost. If this fails too, the next refresh lists the file.
                if saved == nil { saved = try? await database.record(for: record.recordID) }
                // The upload may have begun before a lock and an unlock. A refresh since then can already hold a newer version.
                if let saved, !isLocked, records[id] == nil, !deleted.contains(id) { keep(saved) }
            }.value
        }
    }

    /// The listing that iCloud has now. Nil if there is none, and it deletes one that was deleted here or whose folder was.
    private func listed(_ id: CKRecord.ID) async throws -> CKRecord? {
        do {
            let record = try await database.record(for: id)
            if !deleted.contains(id.recordName), !deleted.contains(record["parent"] as? String ?? Tree.root) { return record }
            try await delete([id])
            return nil
        } catch let error as CKError where error.code == .unknownItem { return nil }
    }

    /// An import must not bring back a file, and a file whose folder is gone would show up at the top.
    private func checkDeleted(_ id: String, in folder: String) throws {
        if deleted.contains(id) { throw VaultError.cloud("It was deleted.") }
        if deleted.contains(folder) { throw VaultError.cloud("Its folder was deleted.") }
    }

    /// Reads the names in iCloud from the start. They never go into `tree`, because the vault can be locked.
    private func wholeList(waiting: () -> Void) async throws -> Tree {
        var list = Tree()
        var since: CKServerChangeToken?
        var more = true
        while more {
            try Task.checkCancellation()
            do {
                let page = try await retrying(waiting: waiting) {
                    try await database.recordZoneChanges(
                        inZoneWith: zone.zoneID, since: since, desiredKeys: ["name", "parent", "isFolder", "trashed"], resultsLimit: nil)
                }
                for result in page.modificationResultsByID.values { list.put(Self.item(try result.get().record)) }
                for deletion in page.deletions { list.remove(deletion.recordID.recordName) }
                (since, more) = (page.changeToken, page.moreComing)
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone { return Tree() }
        }
        return list
    }

    /// Saves new records that only this upload writes, so one that already exists is an earlier try that did arrive.
    /// Returns the records that iCloud confirmed now.
    private func upload(_ new: [CKRecord], waiting: () -> Void) async throws -> [CKRecord] {
        try await retrying(waiting: waiting) {
            for record in new { try checkDeleted(record.recordID.recordName, in: record["parent"] as? String ?? Tree.root) }
            let results = try await saveResults(new)
            var arrived = false
            var errors: [any Error] = []
            var saved: [CKRecord] = []
            for record in new {
                switch results[record.recordID] {
                case .success(let record): saved.append(record)
                case .failure(let error as CKError) where error.code == .serverRecordChanged: arrived = true
                case .failure(let error): errors.append(error)
                case nil: throw VaultError.cloud("iCloud didn’t confirm the upload.")
                }
            }
            // A batch is saved as a whole, so one record that exists means that they all arrived.
            // Otherwise, look for the error that isn't about the batch.
            if !arrived, let error = errors.first(where: { ($0 as? CKError)?.code != .batchRequestFailed }) ?? errors.first { throw error }
            return saved
        }
    }

    /// Waits and tries again when the connection drops or iCloud is busy.
    private func retrying<Value>(waiting: () -> Void, _ body: () async throws -> Value) async throws -> Value {
        var tries = 0
        while true {
            tries += 1
            do { return try await body() } catch let error as CKError where tries < uploadTries && Self.isTemporary(error) {
                waiting()
                let delay = min(retryDelay * (1 << min(tries - 1, 10)), .seconds(60))
                try await Task.sleep(for: max(delay, .seconds(error.retryAfterSeconds ?? 0)))
            }
        }
    }

    private func saveResults(_ new: [CKRecord]) async throws -> [CKRecord.ID: Result<CKRecord, any Error>] {
        do {
            return try await database.modifyRecords(saving: new, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true).saveResults
        } catch let error as CKError where error.code == .partialFailure {
            guard let errors = error.partialErrorsByItemID else { throw error }
            return errors.reduce(into: [:]) { results, item in
                if let id = item.key as? CKRecord.ID { results[id] = .failure(item.value) }
            }
        }
    }

    private static func isTemporary(_ error: CKError) -> Bool {
        switch error.code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy, .serverResponseLost: true
        default: false
        }
    }

    /// Uploads that started here and haven't been confirmed, with their piece counts. Survives a crash.
    private static var pendingUploads: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "pendingUploads") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "pendingUploads") }
    }

    /// What it takes to find an upload again when its file is added once more. No name, and nothing about the content.
    private struct Unfinished: Codable {
        let size: Int64
        let pieceSize: Int64
        var date: Date
    }

    private static var unfinishedUploads: [String: Unfinished] {
        get { UserDefaults.standard.data(forKey: "unfinishedUploads").flatMap { try? JSONDecoder().decode([String: Unfinished].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "unfinishedUploads") }
    }

    /// Runs after a full refresh. A listed file did arrive, even if its confirmation got lost, so its pieces stay.
    private func remove(_ abandoned: [String: Int], except resumable: Set<String>) async {
        let listed = tree  // a lock empties `tree` while this waits, which would make every file look abandoned
        for (id, count) in abandoned {
            if listed.items[id] == nil {
                guard !resumable.contains(id) else { continue }
                Self.unfinishedUploads[id] = nil
                do { try await delete(pieceIDs(id, count: count)) } catch { continue }  // tried again at the next refresh
            }
            (Self.pendingUploads[id], Self.unfinishedUploads[id]) = (nil, nil)
        }
    }

    func setFavorite(_ id: String, _ isFavorite: Bool) async throws(VaultError) {
        try await change(id) { $0["favorited"] = isFavorite ? Date.now : nil }
    }

    func rename(_ id: String, to name: String) async throws(VaultError) {
        guard let item = tree.items[id], item.name != name else { return }
        try await withFreeName(name, for: id, in: item.parent) { free async throws(VaultError) in
            try await change(id) { $0.encryptedValues["name"] = free }
        }
    }

    func move(_ id: String, to folder: String) async throws(VaultError) {
        guard let item = tree.items[id], tree.moveTargets(for: [id]).contains(where: { $0.id == folder }) else { throw .changedElsewhere }
        try await withFreeName(item.name, for: id, in: folder) { free async throws(VaultError) in
            try await change(id) {
                $0["parent"] = folder
                $0.encryptedValues["name"] = free
            }
        }
    }

    func moveToTrash(_ id: String) async throws(VaultError) {
        try await change(id) { $0["trashed"] = Date.now }
    }

    func restore(_ id: String) async throws(VaultError) {
        guard let item = tree.items[id] else { return }
        let folder = tree.restoreParent(for: id)
        try await withFreeName(item.name, for: id, in: folder) { free async throws(VaultError) in
            try await change(id) {
                $0["trashed"] = nil as Date?
                $0["parent"] = folder
                $0.encryptedValues["name"] = free
            }
        }
    }

    /// Contents before their folder. Another device can restore it at any moment, so the list is read again before each item,
    /// and nothing may wait between its last page and the deletion.
    func deleteForever(_ id: String) async throws(VaultError) {
        let mine = generation
        while true {
            let list = listing
            try await refresh(cleansUp: false)
            guard mine == generation else { return }
            guard isComplete else { throw .changedElsewhere }
            guard list == listing else { continue }  // the list started over, maybe in another refresh that read it a while ago
            guard let top = tree.items[id] else { return }
            guard top.trashed != nil else { throw .changedElsewhere }
            guard let item = tree.subtree(of: id).first.flatMap({ tree.items[$0] }) else { return }
            deleted.insert(item.id)  // from now on, an import adds nothing to it
            do {
                // Contents first. If this stops halfway, the item is still listed and can be deleted again.
                try await delete(pieceIDs(item.id, count: item.isFolder ? 0 : Pieces(fileSize: item.size, pieceSize: item.pieceSize).count))
                if !item.isFolder { positions.delete(item.id) }
                try await delete([CKRecord.ID(recordName: item.id, zoneID: zone.zoneID)])
            } catch {
                deleted.remove(item.id)
                throw VaultError(error)
            }
            guard mine == generation else { return }
            drop(item.id)
            if item.id == id { return }
        }
    }

    private func delete(_ ids: [CKRecord.ID]) async throws {
        // shortcut: 200 per request, well under CloudKit's own cap, raise it if deleting huge files is slow
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[start..<min(start + 200, ids.count)])
            for result in try await database.modifyRecords(saving: [], deleting: batch, savePolicy: .ifServerRecordUnchanged, atomically: false).deleteResults
                .values
            {
                do { try result.get() } catch let error as CKError where error.code == .unknownItem {}
            }
        }
    }

    private func pieceIDs(_ id: String, count: Int) -> [CKRecord.ID] {
        (0..<count).map { CKRecord.ID(recordName: "\(id).\($0)", zoneID: pieceZone.zoneID) }
    }

    /// Writes a readable copy to `destination`, or nothing if any part is missing.
    func download(_ item: Item, to destination: URL, progress: (Double) -> Void = { _ in }) async throws(VaultError) {
        let mine = generation
        do {
            try Data().write(to: destination, options: .withoutOverwriting)
            do {
                let handle = try FileHandle(forWritingTo: destination)
                defer { try? handle.close() }
                let count = try pieces(of: item).count
                for index in 0..<count {
                    let data = try await piece(index, of: item)
                    guard mine == generation else { throw CancellationError() }
                    try handle.write(contentsOf: data)
                    progress(Double(index + 1) / Double(count))
                }
            } catch {
                stopReadingAhead()
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        } catch { throw VaultError(error) }
    }

    func pieces(of item: Item) throws(VaultError) -> Pieces {
        guard item.pieceSize > 0 else { throw .damaged(item.name) }
        return Pieces(fileSize: item.size, pieceSize: item.pieceSize)
    }

    func stopReadingAhead() { lastRead = nil }

    /// How far into the file playback can go from here without a connection, in bytes.
    func loadedEnd(of item: Item) -> Int64 {
        guard let lastRead, lastRead.item.id == item.id, let count = try? pieces(of: item).count else { return 0 }
        let missing = (lastRead.index..<count).first { cache[PieceID(item: item.id, index: $0)]?.file == nil } ?? count
        return min(Int64(missing) * item.pieceSize, item.size)
    }

    /// One piece, while the ones after it load in the background, up to `limit` of them.
    func piece(_ index: Int, of item: Item, ahead limit: Int? = nil) async throws(VaultError) -> Data {
        guard !isLocked else { throw VaultError(CancellationError()) }  // a preview can still ask before its screen goes away
        let pieces = try pieces(of: item)
        let mine = generation
        let id = PieceID(item: item.id, index: index)
        lastRead = (item, index, min(limit ?? ahead, ahead))
        var failures = 0
        while true {
            if cache[id] == nil { makeRoom() }  // this piece loads even if there is none
            let download = load(index, of: item, pieces)
            readAhead()
            do {
                if let known = recent.first(where: { $0.id == id }) { return known.data }
                let data = try await Self.open(try await download.task.value, with: cacheKey)
                guard mine == generation else { throw CancellationError() }
                recent = recent.suffix(2) + [(id, data)]
                return data
            } catch {
                // Once more, so a short network drop doesn't end a long video. Clear Cache cancels a download, and that isn't a failure.
                if !(error is CancellationError) { failures += 1 }
                if failures == 2 || mine != generation { throw VaultError(error) }
                if cache[id]?.number == download.number { discard(id) }
            }
        }
    }

    /// Runs again whenever a download ends. Four at a time, so a skip never waits behind a long queue.
    private func readAhead() {
        guard !isWaitingToRetry, loading < 4, let (item, index, ahead) = lastRead, let pieces = try? pieces(of: item) else { return }
        let end = min(index + 1 + (isMetered ? min(ahead, 224) : ahead), pieces.count)  // 896 MB
        for next in index + 1..<max(index + 1, end) where cache[PieceID(item: item.id, index: next)] == nil {
            guard makeRoom() else { return retryLater() }
            _ = load(next, of: item, pieces)
            if loading >= 4 { return }
        }
    }

    private func load(_ index: Int, of item: Item, _ pieces: Pieces) -> Cached {
        let id = PieceID(item: item.id, index: index)
        uses += 1
        if let known = cache[id] {
            cache[id]?.used = uses
            return known
        }
        let number = uses
        let length = pieces.length(index)
        loading += 1
        let task = Task {
            defer {
                loading -= 1
                readAhead()
            }
            do {
                let record = try await database.record(for: CKRecord.ID(recordName: "\(item.id).\(index)", zoneID: pieceZone.zoneID))
                guard let staged = (record["file"] as? CKAsset)?.fileURL else { throw VaultError.damaged(item.name) }
                defer { try? FileManager.default.removeItem(at: staged) }
                guard cache[id]?.number == number else { throw CancellationError() }
                // The system can empty the temporary folder of an app that runs for days.
                if !FileManager.default.fileExists(atPath: cacheFolder?.folder.path ?? "") { cacheFolder = try OpenFiles(in: folder) }
                guard let file = cacheFolder?.folder.appending(path: "\(number).piece") else { throw CancellationError() }
                do {
                    try await Self.seal(staged, to: file, length: length, with: cacheKey, name: item.name)
                    guard cache[id]?.number == number else { throw CancellationError() }
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    throw error
                }
                cache[id]?.file = file
                cacheBytes += Int64(length)
                return file
            } catch {
                // A lock or Clear Cache may have dropped this download, and a newer one may have taken its place.
                guard cache[id]?.number == number else { throw CancellationError() }
                discard(id)
                retryLater()
                throw error
            }
        }
        let download = Cached(number: number, size: length, task: task, used: uses)
        cache[id] = download
        if cache.count > kept { evict() }
        return download
    }

    /// Evicts until 5 GB are free. False if that isn't possible.
    @discardableResult private func makeRoom() -> Bool {
        let now = ContinuousClock.now
        let last = space.flatMap { now - $0.read < spaceAge ? $0 : nil } ?? (read: now, free: freeSpace(), cached: cacheBytes)
        space = last
        while last.free - (5 << 30) < cacheBytes - last.cached { guard evict() else { return false } }
        return true
    }

    /// Deletes the piece unused for longest, or returns false if there is none. Leaves pieces that are about to play or still loading.
    @discardableResult private func evict() -> Bool {
        let (item, first, ahead) = lastRead.map { ($0.item.id, $0.index, $0.ahead) } ?? ("", 0, 0)
        let old = cache.lazy.filter { id, piece in
            piece.file != nil && !(first <= id.index && id.index <= first + ahead && id.item == item)
        }.min { $0.value.used < $1.value.used }
        guard let old else { return false }
        discard(old.key)
        return true
    }

    /// Takes a piece out of the cache. A download that still runs notices, and deletes its own file.
    private func discard(_ id: PieceID) {
        guard let piece = cache.removeValue(forKey: id) else { return }
        piece.task.cancel()
        guard let file = piece.file else { return }
        cacheBytes -= Int64(piece.size)
        try? FileManager.default.removeItem(at: file)
    }

    private func followLoading() {
        let isLoading = lastRead != nil && loading > 0
        if isLoading != isLoadingAhead { isLoadingAhead = isLoading }
    }

    /// Keeps loading after a network drop or low space, even when the player is paused and asks for nothing.
    private func retryLater() {
        guard !isWaitingToRetry else { return }
        isWaitingToRetry = true
        Task {
            try? await Task.sleep(for: retryDelay)
            isWaitingToRetry = false
            readAhead()
        }
    }

    @concurrent private nonisolated static func seal(_ source: URL, to file: URL, length: Int, with key: SymmetricKey, name: String) async throws {
        let data = try Data(contentsOf: source)
        guard data.count == length, let sealed = try AES.GCM.seal(data, using: key).combined else { throw VaultError.damaged(name) }
        try sealed.write(to: file)
    }

    @concurrent private nonisolated static func open(_ file: URL, with key: SymmetricKey) async throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: file)), using: key)
    }

    func thumbnails(_ ids: [String]) async -> [String: Data] {
        let ids = ids.map { CKRecord.ID(recordName: $0, zoneID: zone.zoneID) }
        guard let results = try? await database.records(for: ids, desiredKeys: ["thumbnail"]) else { return [:] }
        return results.reduce(into: [:]) { found, result in
            found[result.key.recordName] = (try? result.value.get())?.encryptedValues["thumbnail"] as? Data
        }
    }

    /// Off the main thread, because a copy between disks can take minutes.
    @concurrent nonisolated static func copy(_ source: URL, to destination: URL) async throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }

    // MARK: Names

    /// An import calls this when it starts, and `forgetNames` when it ends.
    func rememberNames() {
        (remembered, remembersAll) = ([:], isComplete)
        remember(tree)
    }

    func forgetNames() { remembered = nil }

    private func remember(_ list: Tree) {
        for item in list.items.values where item.trashed == nil { remembered?[item.parent, default: []].insert(item.name.lowercased()) }
        remembered?[Tree.root, default: []].formUnion(names(in: Tree.root, of: list))  // with items whose folder is gone
    }

    private func names(in folder: String, of list: Tree, except id: String? = nil) -> Set<String> {
        Set(list.children(of: folder).filter { $0.id != id }.map { $0.name.lowercased() })
    }

    /// Saves under a name that nothing in the folder has. Nothing else can choose that name until the save has ended and `tree` shows the result.
    /// An import also avoids every name that it remembers. `id` is the item that gets the name, and its own name isn't taken for it.
    private func withFreeName<Failure: Error>(
        _ name: String, for id: String? = nil, in folder: String, forImport: Bool = false, _ save: (String) async throws(Failure) -> Void
    ) async throws(Failure) {
        var used = names(in: folder, of: tree, except: id).union(saving[folder] ?? [])
        if forImport { used.formUnion(remembered?[folder] ?? []) }
        let free = Tree.freeName(name, avoiding: used)
        saving[folder, default: []].insert(free.lowercased())
        defer { saving[folder]?.remove(free.lowercased()) }
        remembered?[folder, default: []].insert(free.lowercased())
        try await save(free)
    }

    // MARK: Records

    private func newRecord(_ id: String = UUID().uuidString, named name: String, in folder: String) -> CKRecord {
        let record = CKRecord(recordType: "Item", recordID: CKRecord.ID(recordName: id, zoneID: zone.zoneID))
        record.encryptedValues["name"] = name
        record["parent"] = folder
        record["isFolder"] = Int64(0)
        record["size"] = Int64(0)
        return record
    }

    /// Changes a copy, so a failed save leaves the kept record as the server last sent it.
    private func change(_ id: String, _ edit: (CKRecord) -> Void) async throws(VaultError) {
        guard let record = records[id]?.copy() as? CKRecord else { throw .changedElsewhere }
        let mine = generation
        edit(record)
        do { try await save(record) } catch {
            if case .changedElsewhere = error, mine == generation { try await refresh() }
            throw error
        }
    }

    private func save(_ record: CKRecord) async throws(VaultError) {
        let id = record.recordID.recordName
        let known = records[id]
        do {
            let results = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true).saveResults
            guard let saved = try results[record.recordID]?.get() else { throw VaultError.cloud("iCloud didn’t confirm the change.") }
            guard !isLocked else { return }
            // If a refresh replaced the record in the meantime, that one can be older or newer than this reply.
            // It can also have been deleted since then, and must not come back.
            if records[id] === known, !deleted.contains(id) { keep(saved) } else { try? await refresh() }
        } catch { throw VaultError(error) }
    }

    private func keep(_ record: CKRecord) {
        let item = Self.item(record)
        records[item.id] = record
        tree.put(item)
        if item.trashed == nil { remembered?[item.parent, default: []].insert(item.name.lowercased()) }
    }

    private static func item(_ record: CKRecord) -> Item {
        Item(
            id: record.recordID.recordName,
            name: record.encryptedValues["name"] as? String ?? "Name unavailable",
            parent: record["parent"] as? String ?? Tree.root,
            isFolder: record["isFolder"] as? Int64 == 1,
            size: record["size"] as? Int64 ?? 0,
            pieceSize: record["pieceSize"] as? Int64 ?? 0,
            added: record.creationDate ?? .distantPast,
            trashed: record["trashed"] as? Date,
            info: (record.encryptedValues["info"] as? Data).flatMap { try? JSONDecoder().decode(MediaInfo.self, from: $0) },
            favorited: record["favorited"] as? Date)
    }

    private func drop(_ id: String) {
        records[id] = nil
        tree.remove(id)
        deleted.insert(id)
    }
}
