import AppKit
import ApplicationServices
import CoreGraphics
import IOKit.hid

/// Device-dependent modifier bits (IOKit/hidsystem/IOLLEvent.h). `CGEventFlags.maskCommand`
/// cannot tell the two ⌘ keys apart, these bits can.
private let NX_DEVICELCMDKEYMASK: UInt64 = 0x0000_0008
private let NX_DEVICERCMDKEYMASK: UInt64 = 0x0000_0010

private let kVKEscape: Int64 = 53
private let kVKSpace: Int64 = 49

enum HotkeyEvent: Equatable {
    /// Right ⌘ went down — start capturing immediately so nothing is clipped.
    case pressed
    /// Right ⌘ went up after being held longer than the hold threshold.
    case releasedAfterHold(duration: TimeInterval)
    /// Right ⌘ was tapped (short press) — caller decides whether that starts or ends
    /// a hands-free session.
    case tapped
    /// The press turned out to be a real ⌘-shortcut, or Escape was pressed. Throw the take away.
    case aborted
}

/// Watches the right ⌘ key through a session-level `CGEventTap`.
///
/// Observation is passive with protection off. Active filtering uses a dedicated
/// keyboard run loop, with short locked snapshots shared with the coordinator.
final class RightCommandMonitor {
    typealias Handler = (HotkeyEvent) -> Void

    private let driver: KeyboardEventTapDriving
    private let stateLock = NSRecursiveLock()
    private var installedMode: CGEventTapOptions?
    private var monitoringRequested = false
    private var configurationDirty = false
    private var refreshQueued = false
    private var protectionRequested: Bool
    private var holdThreshold: TimeInterval
    private var configurationError: String?
    private var reconcileModifiers = false
    private let handler: Handler
    private let settings: Settings

    private var isRightCommandDown = false
    private var pressStartedAt: CGEventTimestamp = 0
    /// Set when another key is struck while right ⌘ is held: the user meant a shortcut.
    private var pressWasConsumedByShortcut = false
    /// Keep repeats and key-up paired with a suppressed Space, even after ⌘ is released.
    private var isSpaceSuppressed = false
    /// Set only after the recorder starts successfully, cleared when recording ends.
    private var isRecordingActive = false
    /// True while a hands-free (toggle) session is running, set by the coordinator.
    private var isHandsFreeActive = false

    init(settings: Settings = .shared,
         driver: KeyboardEventTapDriving = KeyboardEventTap(),
         handler: @escaping Handler) {
        self.settings = settings
        self.driver = driver
        self.handler = handler
        protectionRequested = settings.protectRecordingFromSpace
        holdThreshold = settings.holdThreshold
    }

    /// The coordinator publishes both fields atomically after recording starts/stops.
    func setRecordingState(active: Bool, handsFree: Bool) {
        withState {
            isRecordingActive = active
            isHandsFreeActive = active && handsFree
        }
    }

    private func withState<T>(_ work: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return work()
    }

    // MARK: - Permissions
    //
    // Two separate grants, easy to confuse:
    //   Input Monitoring — lets the event tap *see* key events. Without it the tap
    //                      installs but never fires.
    //   Accessibility    — lets the active tap suppress Space and lets us post ⌘V.

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    static var hasInputMonitoringPermission: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    static var hasAllPermissions: Bool {
        hasAccessibilityPermission && hasInputMonitoringPermission
    }

    /// Shows the system "grant Accessibility access" prompt.
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    static func requestInputMonitoringPermission() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func openAccessibilitySettings() {
        open("Privacy_Accessibility")
    }

    static func openInputMonitoringSettings() {
        open("Privacy_ListenEvent")
    }

    private static func open(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Lifecycle

    @discardableResult
    func start() -> Bool {
        driver.sync { [self] in
            withState {
                if monitoringRequested && installedMode != nil { return true }
                monitoringRequested = true
                protectionRequested = settings.protectRecordingFromSpace
                holdThreshold = settings.holdThreshold
                configurationDirty = true
                applyConfigurationIfIdle()
                return installedMode != nil
            }
        }
    }

    /// Mode changes wait for an in-flight gesture and captured Space to finish.
    func refreshConfiguration(forceReinstall: Bool = false) {
        driver.sync { [self] in
            withState {
                protectionRequested = settings.protectRecordingFromSpace
                holdThreshold = settings.holdThreshold
                configurationDirty = true
                if forceReinstall { reinstallRequested = true }
                applyConfigurationIfIdle()
            }
        }
    }

    private var reinstallRequested = false

    private var canReplaceTap: Bool { !isRightCommandDown && !isSpaceSuppressed }

    private func applyConfigurationIfIdle() {
        guard monitoringRequested, configurationDirty, canReplaceTap else { return }
        let desired: CGEventTapOptions = protectionRequested ? .defaultTap : .listenOnly
        configurationDirty = false
        let force = reinstallRequested
        reinstallRequested = false
        guard desired != installedMode || force else {
            configurationError = nil
            return
        }
        let callback: (CGEventType, CGEvent) -> Bool = { [weak self] type, event in
            self?.handle(type: type, event: event) ?? false
        }
        if driver.install(options: desired, handler: callback) {
            installedMode = desired
            configurationError = nil
            return
        }
        // A failed active install must not remove the baseline dictation path.
        if desired == .defaultTap {
            if installedMode != .listenOnly {
                driver.remove()
                installedMode = nil
                if driver.install(options: .listenOnly, handler: callback) { installedMode = .listenOnly }
            }
            configurationError = "Защита Space недоступна — проверьте универсальный доступ."
        } else {
            // Do not leave active interception enabled after an OFF request fails.
            driver.remove()
            installedMode = nil
            configurationError = "Не удалось включить горячую клавишу — проверьте доступы."
        }
    }

    func stop() {
        driver.sync { [self] in
            withState {
                monitoringRequested = false
                driver.remove()
                installedMode = nil
                configurationDirty = false
                reinstallRequested = false
                configurationError = nil
                isRightCommandDown = false
                pressWasConsumedByShortcut = false
                isSpaceSuppressed = false
                reconcileModifiers = false
            }
        }
    }

    var isRunning: Bool { withState { installedMode != nil } }

    var configurationMessage: String? {
        withState {
            if let configurationError { return configurationError }
            if configurationDirty && !canReplaceTap {
                return "Настройка применится после отпускания ⌘ и Space."
            }
            return nil
        }
    }

    // MARK: - Event handling

    /// Returns true only when the event must be removed from the system event stream.
    func handle(type: CGEventType, event: CGEvent) -> Bool {
        let suppress = withState { () -> Bool in
            guard monitoringRequested else { return false }
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                // Keep the captured key paired through re-arm; its repeat is not a
                // new shortcut. The next keyboard event reconciles missed modifiers.
                reconcileModifiers = true
                driver.reenable()
                return false
            }
            if reconcileModifiers && (type == .keyDown || type == .keyUp || type == .flagsChanged) {
                reconcileModifiers = false
                let rightDown = (event.flags.rawValue & NX_DEVICERCMDKEYMASK) != 0
                if isRightCommandDown && !rightDown { handleFlagsChanged(event) }
                if !isRightCommandDown && rightDown && type != .flagsChanged {
                    // A press missed during interruption cannot begin a take halfway through.
                    isRightCommandDown = true
                    pressWasConsumedByShortcut = true
                }
            }
            switch type {
            case .flagsChanged:
                handleFlagsChanged(event)
            case .keyDown:
                return handleKeyDown(event)
            case .keyUp:
                if event.getIntegerValueField(.keyboardEventKeycode) == kVKSpace, isSpaceSuppressed {
                    isSpaceSuppressed = false
                    return true
                }
            default:
                break
            }
            return false
        }
        schedulePendingConfiguration()
        return suppress
    }

    private func schedulePendingConfiguration() {
        let shouldEnqueue = withState { () -> Bool in
            guard configurationDirty, canReplaceTap, !refreshQueued else { return false }
            refreshQueued = true
            return true
        }
        guard shouldEnqueue else { return }
        // Run after the callback returns; never replace a tap from its own callback.
        driver.enqueue { [weak self] in
            guard let self else { return }
            self.withState {
                self.refreshQueued = false
                self.applyConfigurationIfIdle()
            }
        }
    }

    private func handleFlagsChanged(_ event: CGEvent) {
        let rightDown = (event.flags.rawValue & NX_DEVICERCMDKEYMASK) != 0
        guard rightDown != isRightCommandDown else { return }
        isRightCommandDown = rightDown

        if rightDown {
            // Left ⌘ already held means the user is building a shortcut, not dictating.
            if (event.flags.rawValue & NX_DEVICELCMDKEYMASK) != 0 {
                pressWasConsumedByShortcut = true
                return
            }
            pressWasConsumedByShortcut = false
            pressStartedAt = event.timestamp
            dispatch(.pressed)
        } else {
            guard !pressWasConsumedByShortcut else {
                pressWasConsumedByShortcut = false
                dispatch(.aborted)
                return
            }
            let duration = pressDuration(at: event.timestamp)
            if duration >= holdThreshold {
                dispatch(.releasedAfterHold(duration: duration))
            } else {
                dispatch(.tapped)
            }
        }
    }

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if keyCode == kVKSpace {
            if isSpaceSuppressed {
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
                // A fresh press proves the old key was released even if key-up was lost.
                isSpaceSuppressed = false
            }

            let otherModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
            let onlyRightCommand = (event.flags.rawValue & NX_DEVICERCMDKEYMASK) != 0
                && (event.flags.rawValue & NX_DEVICELCMDKEYMASK) == 0
                && event.flags.intersection(otherModifiers).isEmpty
            if protectionRequested, installedMode == .defaultTap,
               isRecordingActive, !isHandsFreeActive,
               isRightCommandDown, !pressWasConsumedByShortcut, onlyRightCommand,
               pressDuration(at: event.timestamp) >= holdThreshold,
               event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                isSpaceSuppressed = true
                return true
            }
        }

        // Escape bails out of a hands-free session.
        if keyCode == kVKEscape, isHandsFreeActive {
            dispatch(.aborted)
            return false
        }

        // A key struck while right ⌘ is down means this was ⌘-something all along.
        if isRightCommandDown, !pressWasConsumedByShortcut {
            pressWasConsumedByShortcut = true
            dispatch(.aborted)
        }
        return false
    }

    private func pressDuration(at timestamp: CGEventTimestamp) -> TimeInterval {
        // Recorder startup runs on the main thread and can delay event delivery.
        // Measure when the keys moved, not when the event tap handles their events.
        guard timestamp >= pressStartedAt else { return 0 }
        return TimeInterval(timestamp - pressStartedAt) / 1_000_000_000
    }

    private func dispatch(_ event: HotkeyEvent) {
        DispatchQueue.main.async { [handler] in handler(event) }
    }
}
