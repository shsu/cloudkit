import Foundation
enum DeviceAuth { static var ok = true; static func biometrics() async -> Bool { ok }; static func passcode() async -> Bool { ok } }
enum PinStore { static var lock: PinLock?; static var broken = false
  static func load() throws -> PinLock? { if broken { throw CocoaError(.fileReadUnknown) }; return lock }
  static func save(_ l: PinLock) throws { if broken { throw CocoaError(.fileWriteUnknown) }; lock = l } }
