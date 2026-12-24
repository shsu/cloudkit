import Foundation

/// What to import from dropped files and folders. Folders are paths of names, each parent before its contents.
nonisolated struct FolderScan: Sendable {
    var folders: [[String]] = []
    var files: [(url: URL, folder: [String])] = []
    var skipped = 0
    /// Folders below the last level. What they hold goes into the folder above.
    var flattened = 0
    var unreadable: [String] = []

    /// Skips hidden files, symbolic links, and packages, and doesn't look inside them. The caller says what a package is, because only Apple systems know.
    static func scan(_ urls: [URL], levels: Int = Tree.levels, isPackage: (URL) -> Bool) -> FolderScan {
        var scan = FolderScan()
        var used: Set<String> = []

        func visit(_ url: URL, in parent: [String]) {
            let name = url.lastPathComponent
            do {
                // The type comes from the path, because a URL that ends in a slash would follow a link.
                let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                let isLink = type == .typeSymbolicLink
                let isHidden = try name.hasPrefix(".") || (!isLink && url.resourceValues(forKeys: [.isHiddenKey]).isHidden == true)
                if isLink || isHidden || (type == .typeDirectory && isPackage(url)) {
                    scan.skipped += 1
                } else if type == .typeDirectory {
                    let contents = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    let contentsInOrder = contents.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    guard parent.count < levels else {
                        scan.flattened += 1
                        for entry in contentsInOrder { visit(entry, in: parent) }
                        return
                    }
                    let own = parent.isEmpty ? Tree.freeName(name, avoiding: used) : name
                    if parent.isEmpty { used.insert(own.lowercased()) }
                    scan.folders.append(parent + [own])
                    for entry in contentsInOrder { visit(entry, in: parent + [own]) }
                } else if type == .typeRegular, FileManager.default.isReadableFile(atPath: url.path) {
                    scan.files.append((url, parent))
                } else {
                    scan.unreadable.append(name)
                }
            } catch { scan.unreadable.append(name) }
        }

        for url in urls { visit(url, in: []) }
        return scan
    }
}
