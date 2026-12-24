import Foundation
import Observation

@Observable final class VaultModel {
    enum Phase { case setup, locked, unlocked }

    private(set) var phase = Phase.locked
    private(set) var tree = Tree()
    private(set) var activity: String?
    var message: String?
    var preview: URL?
    /// The photo, video or recording on screen.
    var viewing: Item?
    var details: Item?
    private(set) var thumbnails: [String: Data] = [:]

    /// Holds off the idle lock. Previews don't count.
    private(set) var isPlaying = false
    /// When playback last paused or ended.
    private(set) var lastPlayed: Date?

    /// Set while something plays. Locking calls it directly, because a hidden screen may not update right away.
    @ObservationIgnored var stopPlayback: (() -> Void)?
    @ObservationIgnored let store: CloudStore
    @ObservationIgnored private var wantedThumbnails: Set<String> = []
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var openFiles: OpenFiles?
    /// Changes on every lock, so slow work can tell that its vault session has ended.
    @ObservationIgnored private var session = 0

    init(store: CloudStore? = nil, folder: URL = .temporaryDirectory.appending(path: "Vault")) {
        self.store = store ?? CloudStore()
        self.folder = folder
        do {
            try OpenFiles.removeLeftovers(in: folder)
            phase = try PinStore.load() == nil ? .setup : .locked
        } catch { message = error.localizedDescription }
    }

    // MARK: Lock

    func unlock(pin: String) async {
        do {
            guard var lock = try PinStore.load() else {
                phase = .setup
                return
            }
            let outcome = lock.attempt(pin)
            try PinStore.save(lock)  // before acting on it, so quitting never refunds a wrong try
            switch outcome {
            case .open: await open()
            case .wrong(let left): message = "Wrong PIN. \(left) \(left == 1 ? "try" : "tries") left before a wait."
            case .wait(let until): message = "Too many wrong PINs. Try again after \(until.formatted(date: .omitted, time: .standard))."
            }
        } catch { message = error.localizedDescription }
    }

    func unlockWithBiometrics() async {
        if await DeviceAuth.biometrics() { await open() }
    }

    /// The first PIN and a forgotten PIN both need the device passcode, so holding an unlocked device isn't enough.
    func setPIN(_ pin: String) async {
        guard let lock = PinLock(pin: pin) else {
            message = "The PIN must be 6 digits."
            return
        }
        guard await DeviceAuth.passcode() else { return }
        do {
            try PinStore.save(lock)
            await open()
        } catch { message = error.localizedDescription }
    }

    func forgotPIN() { phase = .setup }

    func lock() {
        guard phase == .unlocked else { return }
        session += 1
        phase = .locked
        stopPlayback?()
        stopPlayback = nil
        playing(false)
        (preview, message, viewing, details, activity) = (nil, nil, nil, nil, nil)
        (thumbnails, wantedThumbnails) = ([:], [])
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

    /// Keeps going after a lock, so files already picked still arrive.
    func add(_ urls: [URL], to parent: String) async {
        #if os(macOS)
            let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Adding files to the vault")
            defer { ProcessInfo.processInfo.endActivity(awake) }
        #endif
        var failed: [String] = []
        let mine = session
        for (index, url) in urls.enumerated() {
            activity = "Adding \(index + 1) of \(urls.count). Keep the app open…"
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { throw VaultError.cloud("folders can’t be added yet") }
                // Uploads from a private copy, because CloudKit rejects a file that changes while it uploads.
                let uploads = try OpenFiles(in: folder)
                let copy = try uploads.slot(named: url.lastPathComponent)
                try await CloudStore.copy(url, to: copy)
                try await store.addFile(
                    copy, named: url.lastPathComponent, in: parent, thumbnail: await Thumbnail.make(copy), info: await MediaInfo.read(copy),
                    scratch: uploads.folder,
                    waiting: { activity = "Adding \(index + 1) of \(urls.count). Waiting for iCloud…" },
                    progress: { activity = "Adding \(index + 1) of \(urls.count), \($0.formatted(.percent.precision(.fractionLength(0)))). Keep the app open…" }
                )
                if mine == session { tree = store.tree }
            } catch { failed.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        activity = nil
        guard mine == session, phase == .unlocked else {  // Photos can hand over its files after a lock
            if !failed.isEmpty { message = "\(failed.count) of \(urls.count) files weren’t added." }  // no names on the lock screen
            return
        }
        message =
            failed.isEmpty
            ? "Added \(urls.count). The originals are still where they were."
            : "Not added:\n" + failed.joined(separator: "\n")
    }

    /// Adds copies that the photo picker made, then removes them.
    func addPicked(_ files: [URL], to parent: String) async {
        await add(files, to: parent)
        for file in files { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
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
            message = error.localizedDescription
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
        message =
            failed.isEmpty
            ? "Exported \(plan.count) items to “\(target.lastPathComponent)”. These copies are not locked."
            : "Not exported:\n" + failed.joined(separator: "\n")
    }

    private func work(_ label: String, _ body: () async throws(VaultError) -> Void) async {
        guard phase == .unlocked else { return }
        let mine = session
        activity = label
        do { try await body() } catch { if mine == session { message = error.localizedDescription } }
        guard mine == session else { return }
        (activity, tree) = (nil, store.tree)
    }
}
