import Network

/// Tells the store when loading far ahead could use up a data plan.
enum NetworkWatch {
    /// Runs until the app ends, so call it once.
    static func start(for store: CloudStore) {
        Task { for await path in NWPathMonitor() { store.isMetered = path.isExpensive || path.isConstrained } }
    }
}
