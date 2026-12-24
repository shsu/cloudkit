import Foundation
import LocalAuthentication
import Security

enum DeviceAuth {
    static func biometrics() async -> Bool { await ask(.deviceOwnerAuthenticationWithBiometrics) }
    static func passcode() async -> Bool { await ask(.deviceOwnerAuthentication) }

    private static func ask(_ policy: LAPolicy) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = policy == .deviceOwnerAuthenticationWithBiometrics ? "" : nil  // the PIN is the fallback
        return (try? await context.evaluatePolicy(policy, localizedReason: "Open your vault")) ?? false
    }
}

/// Keeps the PIN in this device's Keychain. It never syncs or leaves in a backup to another device.
enum PinStore {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "vault-pin",
        kSecUseDataProtectionKeychain: true,
    ]

    /// Returns nil only when no PIN was ever set. Any other problem throws, so an error can't look like a fresh install.
    static func load() throws -> PinLock? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return try JSONDecoder().decode(PinLock.self, from: data)
    }

    static func save(_ lock: PinLock) throws {
        let value: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(lock), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(value) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw failure(status) }
    }

    private static func failure(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "The Keychain can’t be read (\(status))."])
    }
}
