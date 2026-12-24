import SwiftUI

@main struct CloudVaultApp: App {
    /// The only one, shared with the Mac's app delegate.
    static let model = VaultModel()
    private let model = Self.model
    #if os(iOS)
        @Environment(\.scenePhase) private var scenePhase
        /// A sleeping phone stops uploads and loading.
        private var staysAwake: Bool { model.activity != nil || (model.viewing != nil && model.isLoadingAhead) }
    #else
        @NSApplicationDelegateAdaptor private var lock: MacLock
    #endif

    init() { NetworkWatch.start(for: model.store) }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                #if os(iOS)
                    // Covers the app switcher picture. Locking follows once the app is in the background.
                    .overlay { if scenePhase != .active { Rectangle().fill(.background).ignoresSafeArea() } }
                    .onChange(of: staysAwake) { UIApplication.shared.isIdleTimerDisabled = staysAwake }
                    .onChange(of: scenePhase) {
                        if scenePhase == .inactive { (model.preview, model.details) = (nil, nil) }
                        if scenePhase == .background { model.lock() }
                    }
                #else
                    .background { VaultWindow(lock: lock) }
                #endif
        }
        .commands {
            #if os(macOS)
                CommandGroup(replacing: .newItem) {}  // one window only
            #endif
            CommandGroup(after: .appInfo) {
                Button("Lock Vault") { model.lock() }.keyboardShortcut("l")
            }
        }
    }
}
