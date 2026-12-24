import Foundation
import Observation

@Observable final class VaultModel {
    enum Phase { case locked, unlocked }

    private(set) var phase = Phase.locked
    private(set) var tree = Tree()
    private(set) var activity: String?
    /// Closing the message marks what an import had to say as read. A lock clears it too, and then the next unlock shows it again.
    var message: String? { didSet { if message == nil, phase == .unlocked { imported = nil } } }
    var preview: URL?
    /// The photo, video or recording on screen.
    var viewing: Item?
    var details: Item?
    private(set) var thumbnails: [String: Data] = [:]

    /// Hearts that iCloud hasn't confirmed yet.
    private var savingFavorites: [String: Bool] = [:]

    /// Holds off the idle lock. Previews don't count.
    private(set) var isPlaying = false
    /// When playback last paused or ended.
    private(set) var lastPlayed: Date?

    /// Set while something plays. Locking calls it directly, because a hidden screen may not update right away.
    @ObservationIgnored var stopPlayback: (() -> Void)?
    @ObservationIgnored let store: CloudStore
    /// The iPhone app never shows or calls it.
    let imports: ImportQueue
    /// What imports had to say, until the owner has read it. It can hold names, so only `message` shows it, and only while the vault is open.
    @ObservationIgnored private var imported: String?
    @ObservationIgnored private var wantedThumbnails: Set<String> = []
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var openFiles: OpenFiles?
    /// Changes on every lock, so slow work can tell that its vault session has ended.
    @ObservationIgnored private var session = 0
    /// The system is asking for the owner. A lock ends it, so a late answer can't open a vault that nobody sees.
    @ObservationIgnored private var question: UUID?

    init(store: CloudStore? = nil, folder: URL = .temporaryDirectory.appending(path: "Vault")) {
        let store = store ?? CloudStore()
        (self.store, self.folder) = (store, folder)
        imports = ImportQueue(store: store, folder: folder)
        do { try OpenFiles.removeLeftovers(in: folder) } catch { message = error.localizedDescription }
        imports.onItem = { [weak self] in if let self, phase == .unlocked { tree = self.store.tree } }
        imports.onEnd = { [weak self] in self?.importEnded($0, failed: $1) }
    }

    // MARK: Lock

    func unlock() async {
        guard phase == .locked, question == nil else { return }
        let mine = UUID()
        question = mine
        do {
            let isOwner = try await DeviceAuth.ask()
            guard question == mine else { return }
            question = nil
            if isOwner { await open() }
        } catch {
            guard question == mine else { return }
            question = nil
            message = error.localizedDescription
        }
    }

    func lock() {
        question = nil
        guard phase == .unlocked else { return }
        session += 1
        phase = .locked
        stopPlayback?()
        stopPlayback = nil
        playing(false)
        (preview, message, viewing, details, activity) = (nil, nil, nil, nil, nil)
        (thumbnails, wantedThumbnails, savingFavorites) = ([:], [], [:])
        openFiles = nil  // deletes the readable copies
        store.forget()
        tree = Tree()
    }

    private func open() async {
        guard phase != .unlocked else { return }
        do { openFiles = try OpenFiles(in: folder) } catch {
            message = error.localizedDescription
            return
        }
        phase = .unlocked
        store.unlock()
        if let imported { tell(imported) }
        await refresh()
    }

    // MARK: Browse

    func refresh() async {
        await work("Checking iCloud…") { () async throws(VaultError) in try await store.refresh() }
        await store.positions.refresh()  // after the list is on screen
    }

    func show(_ item: Item) async {
        guard phase == .unlocked else { return }  // locked between the tap and this task
        guard item.media == nil else {
            viewing = item
            return
        }
        let mine = session
        await work("Opening \(item.name)…") { () async throws(VaultError) in
            let copy: URL
            do {
                guard let slot = try openFiles?.slot(named: item.name) else { return }
                copy = slot
            } catch { throw VaultError(error) }
            try await store.download(item, to: copy) { activity = "Opening \(item.name)… \($0.formatted(.percent.precision(.fractionLength(0))))" }
            if mine == session { preview = copy } else { try? FileManager.default.removeItem(at: copy) }
        }
    }

    /// Lends a readable copy of the file, and deletes it afterwards. A lock deletes it at once, and then `use` may fail or never run.
    func withCopy(of item: Item, _ use: (URL) async throws -> Void) async throws {
        guard phase == .unlocked, let copy = try openFiles?.slot(named: item.name) else { return }
        let mine = session
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try await store.download(item, to: copy)
        if mine == session, !Task.isCancelled { try await use(copy) }
    }

    /// Rows ask one by one as they appear. Waiting a moment turns a screenful into one request.
    func wantThumbnail(_ item: Item) async {
        guard phase == .unlocked, item.media != nil, thumbnails[item.id] == nil, wantedThumbnails.insert(item.id).inserted, wantedThumbnails.count == 1 else {
            return
        }
        let mine = session
        try? await Task.sleep(for: .milliseconds(80))
        guard mine == session else { return }
        let ids = Array(wantedThumbnails)
        wantedThumbnails = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            let found = await store.thumbnails(Array(ids[start..<min(start + 100, ids.count)]))
            guard mine == session else { return }
            thumbnails.merge(found) { $1 }
        }
    }

    func addFolder(named name: String, in parent: String) async {
        await work("Creating folder…") { () async throws(VaultError) in try await store.addFolder(named: name, in: parent) }
    }

    func rename(_ item: Item, to name: String) async {
        await work("Renaming…") { () async throws(VaultError) in try await store.rename(item.id, to: name) }
    }

    func moveToTrash(_ item: Item) async { await moveToTrash([item.id]) }

    func moveToTrash(_ ids: Set<String>) async {
        await work("Deleting…") { () async throws(VaultError) in
            try await each(ids) { id async throws(VaultError) in try await store.moveToTrash(id) }
        }
    }

    func move(_ ids: Set<String>, to folder: String) async {
        await work("Moving…") { () async throws(VaultError) in
            try await store.refresh()  // another device may have trashed the folder
            try await each(ids) { id async throws(VaultError) in try await store.move(id, to: folder) }
        }
    }

    /// One failure doesn't stop the rest.
    private func each(_ ids: Set<String>, _ body: (String) async throws(VaultError) -> Void) async throws(VaultError) {
        var errors: [VaultError] = []
        for id in ids { do { try await body(id) } catch { errors.append(error) } }
        guard let error = errors.last else { return }
        throw ids.count == 1 ? error : .cloud("\(errors.count) of \(ids.count) items weren’t changed. \(error.localizedDescription)")
    }

    func restore(_ item: Item) async {
        await work("Restoring…") { () async throws(VaultError) in try await store.restore(item.id) }
    }

    func deleteForever(_ item: Item) async {
        await work("Deleting…") { () async throws(VaultError) in try await store.deleteForever(item.id) }
        await store.positions.send()
    }

    // MARK: Favorites

    func isFavorite(_ item: Item) -> Bool { savingFavorites[item.id] ?? (tree.items[item.id]?.favorited != nil) }

    func toggleFavorite(_ item: Item) async {
        guard phase == .unlocked, savingFavorites[item.id] == nil else { return }
        let mine = session
        let wanted = !isFavorite(item)
        savingFavorites[item.id] = wanted
        do { try await store.setFavorite(item.id, wanted) } catch { if mine == session { tell(error.localizedDescription) } }
        guard mine == session else { return }
        (savingFavorites[item.id], tree) = (nil, store.tree)
    }

    // MARK: Cache

    var cacheBytes: Int64 { store.cacheBytes }
    var isLoadingAhead: Bool { store.isLoadingAhead }

    func clearCache() { store.clearCache() }

    // MARK: Resume

    /// The player calls this when it starts, pauses, ends or closes. A late call after a lock changes nothing.
    func playing(_ isPlaying: Bool) {
        guard isPlaying != self.isPlaying, !isPlaying || phase == .unlocked else { return }
        self.isPlaying = isPlaying
        if !isPlaying { lastPlayed = .now }
    }

    func position(of item: Item) -> Double? { store.positions.all[item.id]?.resume }

    /// Partly watched items with the seconds left. Empty while locked, because the list is.
    var continueWatching: [(item: Item, left: Double)] { tree.continueWatching(store.positions.all) }

    /// The player calls this when it closes, when the vault locks, and once a minute while it plays.
    /// A time that isn't a number changes nothing.
    /// The save goes on after a lock. The task ends when iCloud has it or can't be reached.
    @discardableResult func stopped(_ item: Item, at seconds: Double, duration: Double) -> Task<Void, Never> {
        // One that plays is newer than any earlier stop, even one from a device with a wrong clock.
        // A video that stayed paused counts from its pause, so it doesn't replace what another device played since.
        let known = store.positions.all[item.id]?.saved ?? .distantPast
        let saved = isPlaying ? max(.now, known + 0.001) : lastPlayed ?? .now
        // Only a complete list tells that the file was deleted. The next one removes the position if it was.
        if seconds.isFinite, store.tree.items[item.id] != nil || !store.isComplete {
            store.positions.save(Position(seconds: seconds, duration: duration, saved: saved), for: item.id)
        }
        return Task { await store.positions.send() }
    }

    // MARK: Add and export

    /// Returns when these files and folders are done. Goes on after a lock.
    func add(_ urls: [URL], to parent: String) async { await imports.add(urls, to: parent) }

    /// Adds copies that the photo picker made, and removes them. `missing` counts the ones that it couldn't make.
    func addPicked(_ files: [URL], missing: Int = 0, to parent: String) async { await addPicked(files.count + missing, to: parent) { files } }

    /// The same for copies that still have to be made. The import's line shows from the start, and a cancel reaches `copies` as well.
    func addPicked(_ count: Int, to parent: String, copies: @escaping () async -> [URL]) async {
        await imports.add(count, to: parent, arePicked: true, files: copies)
    }

    private func importEnded(_ summary: String, failed: String?) {
        imported = [imported, summary].compactMap(\.self).joined(separator: "\n\n")
        if phase == .unlocked { tell(summary) } else if let failed { message = failed }
    }

    func export(_ ids: [String], to destination: URL) async {
        let mine = session
        let plan = tree.exportPlan(ids)
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        var failed: [String] = []
        // A new folder each time, so an export never overwrites anything.
        let target = destination.appending(path: "Vault Export \(UUID().uuidString.prefix(8))")
        do { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false) } catch {
            tell(error.localizedDescription)
            return
        }
        var finished = 0
        for (index, entry) in plan.enumerated() where mine == session {
            activity = "Exporting \(index + 1) of \(plan.count)…"
            let url = entry.path.reduce(target) { $0.appending(path: $1) }
            do {
                if entry.item.isFolder {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                } else {
                    try await store.download(entry.item, to: url)
                }
                finished += 1
            } catch { failed.append("\(entry.path.joined(separator: "/")): \(error.localizedDescription)") }
        }
        guard mine == session else {
            message = "The vault locked, so the export stopped after \(finished) of \(plan.count) items."  // no names on the lock screen
            return
        }
        activity = nil
        tell(
            failed.isEmpty
                ? "Exported \(plan.count) items to “\(target.lastPathComponent)”. These copies are not locked."
                : "Not exported:\n" + failed.joined(separator: "\n"))
    }

    /// Keeps a message that nobody has closed yet, because an import can end at any moment.
    private func tell(_ text: String) { message = [text, message].compactMap(\.self).joined(separator: "\n\n") }

    private func work(_ label: String, _ body: () async throws(VaultError) -> Void) async {
        guard phase == .unlocked else { return }
        let mine = session
        activity = label
        do { try await body() } catch { if mine == session { tell(error.localizedDescription) } }
        guard mine == session else { return }
        (activity, tree) = (nil, store.tree)
    }
}
