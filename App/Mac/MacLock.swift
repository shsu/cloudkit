import AppKit
import QuickLookUI
import SwiftUI

/// Locks the vault when the Mac is left alone, and when its window closes. The app delegate does this, so it also works without a window.
final class MacLock: NSObject, NSApplicationDelegate {
    /// Sheets and panels aren't in here, so closing one locks nothing.
    private let vaultWindows = NSHashTable<NSWindow>.weakObjects()
    /// Only a closed window counts as gone. One in full screen or on another Space may not count as visible.
    private var hasClosedWindow = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false  // the tab bar has a button that opens another window
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(lock), name: NSWorkspace.willSleepNotification, object: nil)
        // Without this behavior, the notification waits until the app is in front again.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(lock), name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        Task { await lockWhenIdle() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { lock() }

    func watch(_ window: NSWindow) {
        vaultWindows.add(window)
        hasClosedWindow = false
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, vaultWindows.contains(window) else { return }
        hasClosedWindow = true
        lock()
    }

    /// A closed window can come back as the same one.
    @objc private func windowDidBecomeKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, vaultWindows.contains(window) { hasClosedWindow = false }
    }

    @objc private func lock() {
        CloudVaultApp.model.lock()
        // A closed or hidden window may not update, and would leave an open file on screen.
        if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared()?.close() }
    }

    /// Touch ID can still succeed after the window has closed, and would open a vault that nobody sees.
    private var hasNoWindow: Bool { hasClosedWindow && !vaultWindows.allObjects.contains { $0.isVisible || $0.isMiniaturized } }

    /// Locks after 5 minutes without keyboard or mouse use anywhere on the Mac, and without playback.
    private func lockWhenIdle() async {
        guard let anyInput = CGEventType(rawValue: ~0) else { return }
        let model = CloudVaultApp.model
        while !Task.isCancelled {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            let sincePlayback = model.lastPlayed.map { Date.now.timeIntervalSince($0) }
            // A locked vault may be waiting for Touch ID, and a lock would end that question.
            let isIdle = model.phase == .unlocked && IdleLock.shouldLock(idle: idle, isPlaying: model.isPlaying, sincePlayback: sincePlayback)
            if hasNoWindow || isIdle { lock() }
            try? await Task.sleep(for: .seconds(10))
        }
    }
}

/// Sits behind the vault's screen, and tells the lock which window that is.
struct VaultWindow: NSViewRepresentable {
    let lock: MacLock

    func makeNSView(context: Context) -> NSView {
        let view = Finder()
        view.lock = lock
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        var lock: MacLock?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { lock?.watch(window) }
        }
    }
}
