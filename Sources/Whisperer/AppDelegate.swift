import AppKit
import AVFoundation

private let showSettingsNotification = Notification.Name("com.serp1337.whisperer.showSettings")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private var overlay: OverlayWindow?
    private var permissionPoll: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // A second copy would install a second event tap and a second menu bar icon, and
        // both would race to record. Hand the request to the running one and step aside.
        if handOffToRunningInstance() { return }

        MainMenu.install()

        let statusItem = StatusItemController()
        let overlay = OverlayWindow()
        self.statusItem = statusItem
        self.overlay = overlay

        let controller = DictationController.shared
        controller.onStateChange = { state in
            statusItem.apply(state)
            overlay.apply(state)
        }
        controller.onLevel = { level in
            overlay.update(level: level)
        }
        controller.onTranscript = { text in
            statusItem.setLastTranscript(text)
        }
        controller.onTranscriptForgotten = {
            statusItem.clearLastTranscript()
        }

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(showSettings),
            name: showSettingsNotification,
            object: nil
        )

        AudioRecorder.purgeOrphanedRecordings()

        if AudioRecorder.microphoneAuthorization == .notDetermined {
            AudioRecorder.requestMicrophonePermission { granted in
                Log.app.info("microphone permission granted: \(granted, privacy: .public)")
            }
        }

        startMonitoringOrPromptForAccessibility()

        Log.app.info("""
        launched from \(Bundle.main.bundlePath, privacy: .public) \
        pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public) \
        accessibility=\(RightCommandMonitor.hasAccessibilityPermission, privacy: .public) \
        inputMonitoring=\(RightCommandMonitor.hasInputMonitoringPermission, privacy: .public) \
        apiKey=\(Settings.shared.apiKey != nil, privacy: .public)
        """)

        // Nothing is visible on launch except a menu bar icon, so a first run that still
        // needs setup would look like the app simply failed to start.
        if Settings.shared.apiKey == nil || !RightCommandMonitor.hasAllPermissions {
            showSettings()
        }
    }

    /// Clicking the app in Finder or the Dock while it is already running lands here —
    /// without this, the second launch appears to do nothing at all.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return true
    }

    @objc func showSettings() {
        SettingsWindowController.shared.show()
    }

    @objc func showHistory() {
        HistoryWindowController.shared.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionPoll?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
        DictationController.shared.stopMonitoring()
    }

    // MARK: - Single instance

    private func handOffToRunningInstance() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier ?? "com.serp1337.whisperer"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != me }

        guard !others.isEmpty else { return false }

        Log.app.info("another instance is running, showing its settings and exiting")
        DistributedNotificationCenter.default().postNotificationName(
            showSettingsNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        others.first?.activate()
        NSApp.terminate(nil)
        return true
    }

    // MARK: - Accessibility

    /// A successfully installed tap is *not* proof that dictation works: without Input
    /// Monitoring the tap never fires, and without Accessibility the paste is dropped.
    /// Both are grantable without relaunching, so poll rather than demand a restart.
    private func startMonitoringOrPromptForAccessibility() {
        let installed = DictationController.shared.startMonitoring()
        Log.app.info("event tap installed: \(installed, privacy: .public)")

        if installed, RightCommandMonitor.hasAllPermissions { return }

        if !RightCommandMonitor.hasInputMonitoringPermission {
            RightCommandMonitor.requestInputMonitoringPermission()
        }
        if !RightCommandMonitor.hasAccessibilityPermission {
            RightCommandMonitor.requestAccessibilityPermission()
        }

        permissionPoll?.invalidate()
        permissionPoll = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { return }
                guard RightCommandMonitor.hasAllPermissions else { return }
                // Re-arm the tap: one created before Input Monitoring was granted stays deaf.
                DictationController.shared.refreshHotkeyConfiguration(forceReinstall: true)
                guard DictationController.shared.isMonitoring else { return }

                Log.app.info("permissions complete, event tap re-armed")
                timer.invalidate()
                self.permissionPoll = nil
                self.statusItem?.apply(.idle)
            }
        }
    }
}
