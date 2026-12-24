import Foundation
enum DeviceAuth { static var ok = true; static var error: (any Error)?; static var onAsk: (() async -> Void)?
  static func ask() async throws -> Bool { await onAsk?(); if let error { throw error }; return ok } }
