import Foundation
import Observation

/// Adds files and folders to the vault, one after another. It goes on after a lock, so nothing it shows may hold a name.
@Observable final class ImportQueue {
    /// What it is doing, for the Mac's screen. Nil when the queue is empty.
    private(set) var progress: String?

    /// Runs after each file or folder that arrived.
    @ObservationIgnored var onItem: () -> Void = {}
    /// Runs when the queue is empty, with a summary that can hold names, and with a line without names if something failed.
    @ObservationIgnored var onEnd: (_ summary: String, _ failed: String?) -> Void = { _, _ in }

    /// In the app's folder for readable files, while the queue has work. `PickedMedia` puts its copies there.
    /// The system can go on with a copy after a cancel. It fails once this folder is gone, or goes away with the next import.
    nonisolated static let pickedFolder = "Picked"

    private struct Tally {
        var total = 0, begun = 0, added = 0, skipped = 0, flattened = 0
        /// Photos and videos that the photo picker couldn't hand over.
        var missing = 0
        var failed: [String] = []
    }

    @ObservationIgnored private let store: CloudStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var tally = Tally()
    /// From a cancel until the work that it stopped has ended. A listing that goes on can still report its progress.
    @ObservationIgnored private var isStopping = false
    /// The work that isn't done yet, in order. Each task waits for the one before it, so only the first one runs.
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    #if os(macOS)
        @ObservationIgnored private var awake: (any NSObjectProtocol)?
    #endif

    init(store: CloudStore, folder: URL) { (self.store, self.folder) = (store, folder) }

    /// Joins the queue, and returns when these files and folders are done.
    func add(_ urls: [URL], to parent: String) async {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        await add(urls.count, to: parent, arePicked: false) { urls }
        for url in scoped { url.stopAccessingSecurityScopedResource() }
    }

    /// `files` starts at once, even behind other work. The queue removes picked files, each in its own folder, after use.
    func add(_ count: Int, to parent: String, arePicked: Bool, files: @escaping () async -> [URL]) async {
        if tasks.isEmpty { begin() }
        tally.total += count
        let previous = tasks.last
        let levels = max(Tree.levels - store.tree.depth(of: parent), 0)  // read now, because a lock empties the list
        let task = Task {
            let urls = await files()
            if !Task.isCancelled {
                tally.begun += count - urls.count
                tally.missing += count - urls.count
            }
            await previous?.value
            await run(urls, to: parent, levels: levels, arePicked: arePicked)
            tasks.removeFirst()
            guard let next = tasks.first else { return end() }
            if !next.isCancelled { (isStopping, progress) = (false, "Preparing…") }  // it may still be copying
        }
        tasks.append(task)
        await task.value
    }

    /// Stops before the next batch of pieces and drops the rest of the queue. Finished files stay. The next refresh cleans up the unfinished one.
    func cancel() {
        guard !tasks.isEmpty else { return }
        for task in tasks { task.cancel() }
        isStopping = true
        progress = "Stopping…"
    }

    private func begin() {
        (tally, isStopping) = (Tally(), false)
        progress = "Preparing…"
        try? FileManager.default.createDirectory(at: folder.appending(path: Self.pickedFolder), withIntermediateDirectories: true)
        store.rememberNames()
        #if os(macOS)
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Adding files to the vault")
        #endif
    }

    private func end() {
        progress = nil
        try? FileManager.default.removeItem(at: folder.appending(path: Self.pickedFolder))
        store.forgetNames()
        #if os(macOS)
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
        #endif
        let (failed, total) = (tally.failed.count + tally.missing, tally.total)
        var lines: [String] = []
        // A cancel can come too late to stop anything.
        let isCancelled = tally.added + failed < total
        if isCancelled { lines.append("Cancelled. Added \(tally.added) of \(tally.total).") }
        if !tally.failed.isEmpty { lines += ["Not added:"] + tally.failed }
        if !isCancelled, tally.failed.isEmpty, tally.added > 0 { lines.append("Added \(tally.added). The originals are still where they were.") }
        if tally.missing > 0 { lines.append("\(tally.missing) couldn’t be read from Photos.") }
        if tally.skipped > 0 { lines.append("Skipped \(tally.skipped) hidden files, links or packages.") }
        if tally.flattened > 0 {
            lines.append("The vault has two levels of folders. Files from deeper folders (\(tally.flattened)) went into the folder above.")
        }
        tally = Tally()  // it holds names
        if !lines.isEmpty { onEnd(lines.joined(separator: "\n"), failed > 0 ? "\(failed) of \(total) files weren’t added." : nil) }
    }

    private func run(_ urls: [URL], to parent: String, levels: Int, arePicked: Bool) async {
        func removePicked(_ file: URL) { if arePicked { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }
        defer { for url in urls { removePicked(url) } }
        guard !Task.isCancelled else { return }
        let found = await Self.scan(urls, levels: levels)
        tally.total += found.folders.count + found.files.count + found.unreadable.count - urls.count
        tally.begun += found.unreadable.count
        tally.skipped += found.skipped
        tally.flattened += found.flattened
        tally.failed += found.unreadable.map { "\($0): It couldn’t be read." }

        // The IDs of the folders that exist now, so nothing lands anywhere else when one of them fails.
        var made: [[String]: String] = [[]: parent]
        func id(of folder: [String]) throws -> String {
            guard let id = made[folder] else { throw VaultError.cloud("Its folder wasn’t added.") }
            return id
        }
        for path in found.folders {
            await item(path) {
                let above = try id(of: path.dropLast())
                made[path] = try await store.addFolder(named: path.last ?? "", in: above) { self.show(". Waiting for iCloud…") }
            }
        }
        for file in found.files {
            let name = file.url.lastPathComponent
            await item(file.folder + [name]) {
                let target = try id(of: file.folder)
                // Uploads from a private copy, because CloudKit rejects a file that changes while it uploads.
                let uploads = try OpenFiles(in: folder)
                let copy = try uploads.slot(named: name)
                try await CloudStore.copy(file.url, to: copy)
                guard try copy.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw VaultError.cloud("It changed after it was chosen.")
                }
                try await store.addFile(
                    copy, named: name, in: target, thumbnail: await Thumbnail.make(copy), info: await MediaInfo.read(copy), scratch: uploads.folder,
                    waiting: { self.show(". Waiting for iCloud…") },
                    progress: { show(", \($0.formatted(.percent.precision(.fractionLength(0)))). Keep the app open…") })
            }
            removePicked(file.url)
        }
    }

    /// Runs one step of the queue. A failure doesn't stop the ones after it.
    private func item(_ path: [String], _ body: () async throws -> Void) async {
        guard !Task.isCancelled else { return }
        tally.begun += 1
        show(". Keep the app open…")
        do {
            try await body()
            tally.added += 1
            onItem()
        } catch {
            // After a cancel, the summary says how many arrived, and this one didn't.
            if !Task.isCancelled { tally.failed.append("\(path.joined(separator: "/")): \(error.localizedDescription)") }
        }
    }

    private func show(_ state: String) { if !isStopping { progress = "Adding \(tally.begun) of \(tally.total)\(state)" } }

    @concurrent private nonisolated static func scan(_ urls: [URL], levels: Int) async -> FolderScan {
        FolderScan.scan(urls, levels: levels) { (try? $0.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true }
    }
}
