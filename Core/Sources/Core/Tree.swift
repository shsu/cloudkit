import Foundation

nonisolated struct Item: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var parent: String
    var isFolder: Bool
    var size: Int64
    var pieceSize: Int64
    var added: Date
    var trashed: Date?
    var info: MediaInfo?
}

/// Everything in the vault except file contents, keyed by CloudKit record name.
nonisolated struct Tree {
    static let root = ""
    private(set) var items: [String: Item] = [:]

    init(_ items: [Item] = []) { for item in items { self.items[item.id] = item } }

    mutating func put(_ item: Item) { items[item.id] = item }
    mutating func remove(_ id: String) { items[id] = nil }

    func children(of folder: String) -> [Item] {
        items.values
            .filter { $0.trashed == nil && shownIn($0) == folder }
            .sorted {
                if $0.isFolder != $1.isFolder { return $0.isFolder }
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    /// Usually its folder. The top if another device deleted that folder, or if two devices moved folders into each other.
    private func shownIn(_ item: Item) -> String {
        items[item.parent] == nil || isInLoop(item) ? Self.root : item.parent
    }

    private func isInLoop(_ item: Item) -> Bool {
        guard item.isFolder else { return false }
        var seen: Set<String> = []
        var next = item.parent
        while let folder = items[next], seen.insert(next).inserted {
            if next == item.id { return true }
            next = folder.parent
        }
        return false
    }

    /// Folders that all of these items can move to, with paths to tell equal names apart.
    func moveTargets(for ids: Set<String>) -> [(id: String, path: String)] {
        let parents = Set(ids.compactMap { items[$0]?.parent })
        let current = parents.count == 1 ? parents.first : nil
        var seen = ids  // a selected folder and everything in it is skipped
        func walk(_ folder: String, _ path: String) -> [(id: String, path: String)] {
            children(of: folder).filter { $0.isFolder && seen.insert($0.id).inserted }.flatMap { item in
                let path = path.isEmpty ? item.name : "\(path) / \(item.name)"
                return [(item.id, path)] + walk(item.id, path)
            }
        }
        return ([(Self.root, "Vault")] + walk(Self.root, "")).filter { $0.id != current }
    }

    /// The trash still takes up iCloud storage, so it counts.
    var usage: (files: Int, bytes: Int64) {
        items.values.reduce((0, 0)) { $1.isFolder ? $0 : ($0.0 + 1, $0.1 + $1.size) }
    }

    var trash: [Item] {
        items.values.filter { $0.trashed != nil }.sorted { ($0.trashed ?? .distantPast, $0.id) > ($1.trashed ?? .distantPast, $1.id) }
    }

    /// The item and everything inside it, contents before their folder.
    func subtree(of id: String) -> [String] {
        let byParent = Dictionary(grouping: items.values, by: shownIn)
        var seen: Set<String> = []
        func walk(_ id: String) -> [String] {
            guard seen.insert(id).inserted else { return [] }
            return (byParent[id] ?? []).flatMap { walk($0.id) } + [id]
        }
        return walk(id)
    }

    func freeName(_ name: String, in folder: String) -> String {
        Self.freeName(name, avoiding: Set(children(of: folder).map { $0.name.lowercased() }))
    }

    /// Where a restored item goes: its old folder, or the top if that folder is missing or in the trash.
    func restoreParent(for id: String) -> String {
        guard let parent = items[id]?.parent else { return Self.root }
        var seen: Set<String> = []
        var folder = parent
        while folder != Self.root {
            guard let next = items[folder], next.trashed == nil, seen.insert(folder).inserted else { return Self.root }
            folder = next.parent
        }
        return parent
    }

    /// Items with their path below the export folder, each folder before its contents.
    func exportPlan(_ ids: [String]) -> [(item: Item, path: [String])] {
        func walk(_ list: [Item], under path: [String]) -> [(item: Item, path: [String])] {
            var used: Set<String> = []
            return list.flatMap { item -> [(item: Item, path: [String])] in
                let name = Self.freeName(safeFileName(item.name), avoiding: used)
                used.insert(name.lowercased())
                return [(item, path + [name])] + (item.isFolder ? walk(children(of: item.id), under: path + [name]) : [])
            }
        }
        return walk(ids.compactMap { items[$0] }, under: [])
    }

    /// Compares without case, like the default Mac file system.
    private static func freeName(_ name: String, avoiding used: Set<String>) -> String {
        guard used.contains(name.lowercased()) else { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        for n in 2... {
            let candidate = "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)")
            if !used.contains(candidate.lowercased()) { return candidate }
        }
        fatalError("unreachable")
    }
}

/// Names come from the cloud, so one must never act as a path.
nonisolated func safeFileName(_ name: String) -> String {
    let cleaned = String(name.map { "/:\0".contains($0) ? "-" : $0 })
    return ["", ".", ".."].contains(cleaned) ? "_" : cleaned
}
