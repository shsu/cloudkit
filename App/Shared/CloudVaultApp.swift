import SwiftUI

@main struct CloudVaultApp: App {
    /// The only one, shared with the Mac's app delegate.
    static let model = VaultModel()
    private let model = Self.model
    #if os(iOS)
        @Environment(\.scenePhase) private var scenePhase
        /// Asks once each time the app comes to the front. The question itself makes the app inactive for a moment, so a cancel must not ask again.
        @State private var asksOnReturn = true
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
                    .onChange(of: scenePhase, initial: true) {
                        if scenePhase == .inactive { (model.preview, model.details) = (nil, nil) }
                        if scenePhase == .background {
                            model.lock()
                            asksOnReturn = true
                        }
                        if scenePhase == .active, asksOnReturn {
                            asksOnReturn = false
                            Task { await model.unlock() }
                        }
                    }
                #else
                    .background { VaultWindow(lock: lock) }
                #endif
        }
        .commands {
            #if os(macOS)
                MacCommands(model: model)
            #endif
            CommandGroup(after: .appInfo) {
                Button("Lock Vault") { model.lock() }.keyboardShortcut("l").disabled(model.phase == .locked)
            }
        }
    }
}
