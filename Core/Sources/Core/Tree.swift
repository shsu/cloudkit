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
    /// When it became a favorite.
    var favorited: Date?
}

nonisolated enum SortKey: String, CaseIterable { case name, added, size, length }

/// Everything in the vault except file contents, keyed by CloudKit record name.
nonisolated struct Tree {
    static let root = ""
    /// How deep folders can lie. New ones, moves, and imports keep to it. Deeper ones that exist still work.
    static let levels = 2
    private(set) var items: [String: Item] = [:]

    init(_ items: [Item] = []) { for item in items { self.items[item.id] = item } }

    mutating func put(_ item: Item) { items[item.id] = item }
    mutating func remove(_ id: String) { items[id] = nil }

    func children(of folder: String, by key: SortKey = .name, descending: Bool = false) -> [Item] {
        Self.sorted(items.values.filter { $0.trashed == nil && shownIn($0) == folder }, by: key, descending: descending)
    }

    /// Items anywhere in the vault whose name contains the text, each with the path of its folder.
    func search(_ text: String, by key: SortKey, descending: Bool) -> [(item: Item, path: String)] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let found = Self.sorted(items.values.filter { $0.name.localizedStandardContains(text) }, by: key, descending: descending)
        return found.compactMap { item in
            foldersAbove(item).map { (item, $0.isEmpty ? "Vault" : $0.joined(separator: " / ")) }
        }
    }

    /// Files with a heart, latest first.
    var favorites: [Item] {
        items.values.filter { !$0.isFolder && $0.favorited != nil && foldersAbove($0) != nil }
            .sorted { ($1.favorited ?? .distantPast, $0.id) < ($0.favorited ?? .distantPast, $1.id) }
    }

    func favorites(by key: SortKey, descending: Bool) -> [Item] { Self.sorted(favorites, by: key, descending: descending) }

    /// Partly watched items with the seconds left, most recent first.
    func continueWatching(_ positions: [String: Position]) -> [(item: Item, left: Double)] {
        let recent = positions.sorted { $0.value.saved == $1.value.saved ? $0.key < $1.key : $0.value.saved > $1.value.saved }
        let found = recent.lazy.compactMap { id, position -> (item: Item, left: Double)? in
            guard position.duration > 0, let resume = position.resume, let item = items[id], foldersAbove(item) != nil else { return nil }
            return (item, position.duration - resume)
        }
        return Array(found.prefix(10))
    }

    /// Folders first. Items without a value for the key go last in both directions, and equal ones stay in order of name.
    private static func sorted(_ items: [Item], by key: SortKey, descending: Bool) -> [Item] {
        func value(_ item: Item) -> Double? {
            switch key {
            case .name: nil
            case .added: item.added.timeIntervalSinceReferenceDate
            case .size: item.isFolder ? nil : Double(item.size)
            case .length: item.isFolder ? nil : item.info?.duration.flatMap { $0.isFinite ? $0 : nil }
            }
        }
        return items.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            let (first, second) = (value($0), value($1))
            if first != second {
                guard let first else { return false }
                guard let second else { return true }
                return descending ? first > second : first < second
            }
            let order = $0.name.localizedStandardCompare($1.name)
            if order == .orderedSame { return $0.id < $1.id }
            return order == (key == .name && descending ? .orderedDescending : .orderedAscending)
        }
    }

    /// The names of the folders that an item is shown in, from the top down. Nil if the item or one of them is in the trash.
    private func foldersAbove(_ item: Item) -> [String]? {
        guard item.trashed == nil else { return nil }
        var names: [String] = []
        var seen: Set<String> = [item.id]
        var next = shownIn(item)
        while let folder = items[next] {
            guard folder.trashed == nil, seen.insert(next).inserted else { return nil }
            names.append(folder.name)
            next = shownIn(folder)
        }
        return names.reversed()
    }

    /// 0 for the top, and 1 for a folder there. One that isn't in the list counts as a folder at the top.
    func depth(of folder: String) -> Int {
        var (depth, next) = (0, folder)
        while next != Self.root, depth <= items.count {
            depth += 1
            next = items[next].map(shownIn) ?? Self.root
        }
        return depth
    }

    /// Whether these items hold too many levels of folders to go in there.
    func isTooDeep(_ ids: Set<String>, in folder: String) -> Bool {
        func height(_ item: Item) -> Int { item.isFolder ? 1 + (children(of: item.id).map(height).max() ?? 0) : 0 }
        let height = ids.compactMap { items[$0].map(height) }.max() ?? 0
        return height > 0 && depth(of: folder) + height > Self.levels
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
        return ([(Self.root, "Vault")] + walk(Self.root, "")).filter { $0.id != current && !isTooDeep(ids, in: $0.id) }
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
    static func freeName(_ name: String, avoiding used: Set<String>) -> String {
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
