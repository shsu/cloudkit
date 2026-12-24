import SwiftUI

@main struct CloudVaultApp: App {
    @State private var model = VaultModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                #if os(iOS)
                    // Covers the app switcher picture. Locking follows once the app is in the background.
                    .overlay { if scenePhase != .active { Rectangle().fill(.background).ignoresSafeArea() } }
                    .onChange(of: model.activity) { UIApplication.shared.isIdleTimerDisabled = model.activity != nil }  // a sleeping phone stops uploads
                    .onChange(of: scenePhase) {
                        if scenePhase == .inactive { (model.preview, model.details) = (nil, nil) }
                        if scenePhase == .background { model.lock() }
                    }
                #else
                    .task { await lockWhenIdle() }
                    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in model.lock() }
                    .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in model.lock() }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.lock() }
                #endif
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Lock Vault") { model.lock() }.keyboardShortcut("l")
            }
        }
    }

    #if os(macOS)
        /// Locks after 5 minutes without keyboard or mouse use anywhere on the Mac.
        private func lockWhenIdle() async {
            guard let anyInput = CGEventType(rawValue: ~0) else { return }
            while !Task.isCancelled {
                if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) > 300 { model.lock() }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    #endif
}
