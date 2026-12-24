import Foundation

/// Owns the readable copies made while the vault is open. It cannot be copied, and the copies are deleted when it goes away.
struct OpenFiles: ~Copyable {
    let folder: URL

    init(in base: URL) throws {
        folder = base.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
        #endif
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A new location for one file, in its own folder so that equal names never collide.
    borrowing func slot(named name: String) throws -> URL {
        let own = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
        return own.appending(path: safeFileName(name))
    }

    static func removeLeftovers(in base: URL) throws {
        if FileManager.default.fileExists(atPath: base.path) { try FileManager.default.removeItem(at: base) }
    }
}
