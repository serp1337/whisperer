import AppKit
import ApplicationServices
import CoreGraphics
import IOKit.hid

/// Device-dependent modifier bits (IOKit/hidsystem/IOLLEvent.h). `CGEventFlags.maskCommand`
/// cannot tell the two ⌘ keys apart, these bits can.
private let NX_DEVICELCMDKEYMASK: UInt64 = 0x0000_0008
private let NX_DEVICERCMDKEYMASK: UInt64 = 0x0000_0010

private let kVKEscape: Int64 = 53

enum HotkeyEvent {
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
/// The tap is passive (`.listenOnly`), so ⌘-shortcuts keep working normally; we only
/// notice that the key moved. Requires Accessibility permission.
final class RightCommandMonitor {
    typealias Handler = (HotkeyEvent) -> Void

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let handler: Handler

    private var isRightCommandDown = false
    private var pressStartedAt: CFAbsoluteTime = 0
    /// Set when another key is struck while right ⌘ is held: the user meant a shortcut.
    private var pressWasConsumedByShortcut = false
    /// True while a hands-free (toggle) session is running, set by the coordinator.
    var isHandsFreeActive = false

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    // MARK: - Permissions
    //
    // Two separate grants, easy to confuse:
    //   Input Monitoring — lets the event tap *see* key events. Without it the tap
    //                      installs but never fires.
    //   Accessibility    — lets us *post* the synthetic ⌘V. Without it recording works
    //                      and the text silently never lands.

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
        guard eventTap == nil else { return true }

        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<RightCommandMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handle(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: context
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRightCommandDown = false
    }

    var isRunning: Bool { eventTap != nil }

    // MARK: - Event handling

    private func handle(type: CGEventType, event: CGEvent) {
        // The system disables a tap that takes too long or when the user hits certain
        // security-sensitive input; re-arm it instead of silently going deaf.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        switch type {
        case .flagsChanged:
            handleFlagsChanged(event)
        case .keyDown:
            handleKeyDown(event)
        default:
            break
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
            pressStartedAt = CFAbsoluteTimeGetCurrent()
            dispatch(.pressed)
        } else {
            guard !pressWasConsumedByShortcut else {
                pressWasConsumedByShortcut = false
                dispatch(.aborted)
                return
            }
            let duration = CFAbsoluteTimeGetCurrent() - pressStartedAt
            if duration >= Settings.shared.holdThreshold {
                dispatch(.releasedAfterHold(duration: duration))
            } else {
                dispatch(.tapped)
            }
        }
    }

    private func handleKeyDown(_ event: CGEvent) {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // Escape bails out of a hands-free session.
        if keyCode == kVKEscape, isHandsFreeActive {
            dispatch(.aborted)
            return
        }

        // A key struck while right ⌘ is down means this was ⌘-something all along.
        if isRightCommandDown, !pressWasConsumedByShortcut {
            pressWasConsumedByShortcut = true
            dispatch(.aborted)
        }
    }

    private func dispatch(_ event: HotkeyEvent) {
        DispatchQueue.main.async { [handler] in handler(event) }
    }
}
