import LocalAuthentication

enum DeviceAuth {
    /// Shows the system's own prompt: Face ID or Touch ID, with the device passcode or Mac password as the fallback. False after a cancel.
    static func ask() async throws -> Bool {
        do { return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your vault") } catch let error as LAError
            where [.userCancel, .systemCancel, .appCancel].contains(error.code)
        { return false }
    }
}
