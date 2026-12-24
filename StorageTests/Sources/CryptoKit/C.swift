import Foundation
// Stand-in: a tagged XOR, only so the calling code can run on Linux.
public struct SymmetricKey: Sendable { public enum S { case bits256 }; let k: UInt8; public init(size: S) { k = .random(in: 1...255) } }
public enum AES { public enum GCM { public struct SealedBox { public var combined: Data?; public init(combined: Data) throws { self.combined = combined } }
  public static func seal(_ d: Data, using k: SymmetricKey) throws -> SealedBox { try SealedBox(combined: Data([k.k]) + Data(d.map { $0 ^ k.k })) }
  public static func open(_ b: SealedBox, using k: SymmetricKey) throws -> Data { guard b.combined!.first == k.k else { throw CocoaError(.fileReadCorruptFile) }; return Data(b.combined!.dropFirst().map { $0 ^ k.k }) } } }
