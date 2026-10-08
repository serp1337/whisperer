import CoreGraphics
import Foundation
import Testing
@testable import Whisperer

@Suite(.serialized)
@MainActor
struct RightCommandMonitorTests {
    private let rightCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)
    private let leftCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08)

    private final class FakeTap: KeyboardEventTapDriving {
        var installedModes: [CGEventTapOptions] = []
        var failActive = false
        var failPassive = false
        var reenableCount = 0
        var removalCount = 0
        var pending: [() -> Void] = []
        var callback: ((CGEventType, CGEvent) -> Bool)?

        func sync<T>(_ work: @escaping () -> T) -> T { work() }
        func enqueue(_ work: @escaping () -> Void) { pending.append(work) }
        func install(options: CGEventTapOptions,
                     handler: @escaping (CGEventType, CGEvent) -> Bool) -> Bool {
            installedModes.append(options)
            if options == .defaultTap && failActive { return false }
            if options == .listenOnly && failPassive { return false }
            callback = handler
            return true
        }
        func reenable() { reenableCount += 1 }
        func remove() { removalCount += 1; callback = nil }
        func flush() {
            while !pending.isEmpty { pending.removeFirst()() }
        }
    }

    private final class Session {
        let suite = "WhispererTests.\(UUID().uuidString)"
        let defaults: UserDefaults
        let settings: Settings
        let driver = FakeTap()
        var events: [HotkeyEvent] = []
        lazy var monitor = RightCommandMonitor(settings: settings, driver: driver) { [weak self] in
            self?.events.append($0)
        }

        init(protection: Bool = true) {
            defaults = UserDefaults(suiteName: suite)!
            settings = Settings(defaults: defaults)
            settings.protectRecordingFromSpace = protection
            monitor.setRecordingState(active: true, handsFree: false)
            #expect(monitor.start())
        }

        deinit { defaults.removePersistentDomain(forName: suite) }
    }

    private func send(_ session: Session, _ type: CGEventType, key: CGKeyCode = 49,
                      flags: CGEventFlags = [], at time: TimeInterval,
                      repeatKey: Bool = false) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type != .keyUp)!
        event.type = type
        event.flags = flags
        event.timestamp = 10_000_000_000 + CGEventTimestamp((time * 1_000_000_000).rounded())
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        return session.monitor.handle(type: type, event: event)
    }

    private func press(_ session: Session) {
        #expect(!send(session, .flagsChanged, key: 54, flags: rightCommand, at: 0))
    }

    private func drainEvents() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func testProtectionDefaultsOffAndPersists() async {
        let suite = "WhispererTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults)
        #expect(!settings.protectRecordingFromSpace)
        settings.protectRecordingFromSpace = true
        #expect(Settings(defaults: defaults).protectRecordingFromSpace)
    }

    @Test func testDisabledProtectionPreservesShortcutCancellation() async {
        let session = Session(protection: false)
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 1))
        #expect(!send(session, .keyUp, flags: rightCommand, at: 1.1))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testSpaceAtHoldThresholdPreservesTakeUntilCommandRelease() async {
        let session = Session()
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 0.35))
        #expect(send(session, .keyUp, flags: rightCommand, at: 0.4))
        #expect(!send(session, .flagsChanged, key: 54, at: 1))
        await drainEvents()
        #expect(session.events == [.pressed, .releasedAfterHold(duration: 1)])
    }

    @Test func testQuickSpaceRemainsShortcutEvenWhenRepeatedPastThreshold() async {
        let session = Session()
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 0.1))
        #expect(!send(session, .keyDown, flags: rightCommand, at: 1, repeatKey: true))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testQuickSpaceIsNotSuppressedWhenDeliveryWaitsForRecorderStartup() async throws {
        let session = Session()
        let command = CGEvent(keyboardEventSource: nil, virtualKey: 54, keyDown: true)!
        command.type = .flagsChanged
        command.flags = rightCommand
        command.timestamp = 10_000_000_000
        let space = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)!
        space.flags = rightCommand
        space.timestamp = command.timestamp + 100_000_000

        #expect(!session.monitor.handle(type: .flagsChanged, event: command))
        // Audio startup can hold up delivery longer than the 350 ms hold threshold.
        try await Task.sleep(for: .milliseconds(500))
        #expect(!session.monitor.handle(type: .keyDown, event: space))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testQuickTapRemainsTapWhenReleaseDeliveryIsDelayed() async throws {
        let session = Session()
        let command = CGEvent(keyboardEventSource: nil, virtualKey: 54, keyDown: true)!
        command.type = .flagsChanged
        command.flags = rightCommand
        command.timestamp = 10_000_000_000
        let release = CGEvent(keyboardEventSource: nil, virtualKey: 54, keyDown: false)!
        release.type = .flagsChanged
        release.flags = []
        release.timestamp = command.timestamp + 100_000_000

        #expect(!session.monitor.handle(type: .flagsChanged, event: command))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!session.monitor.handle(type: .flagsChanged, event: release))
        await drainEvents()
        #expect(session.events == [.pressed, .tapped])
    }

    @Test func testUsesConfiguredThreshold() async {
        let session = Session()
        session.settings.holdThreshold = 0.8
        session.monitor.refreshConfiguration()
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 0.5))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testNoSuppressionWhenRecorderDidNotStart() async {
        let session = Session()
        session.monitor.setRecordingState(active: false, handsFree: false)
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 1))
    }

    @Test func testLeftCommandSpacePassesThrough() async {
        let session = Session()
        #expect(!send(session, .flagsChanged, key: 55, flags: leftCommand, at: 0))
        #expect(!send(session, .keyDown, flags: leftCommand, at: 1))
        await drainEvents()
        #expect(session.events == [])
    }

    @Test func testAdditionalModifiersKeepTheirShortcuts() async {
        for extra in [CGEventFlags.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn, leftCommand] {
            let session = Session()
            press(session)
            #expect(!send(session, .keyDown, flags: rightCommand.union(extra), at: 1))
            await drainEvents()
            #expect(session.events == [.pressed, .aborted])
        }
    }

    @Test func testOtherCommandShortcutsStillCancel() async {
        let session = Session()
        press(session)
        #expect(!send(session, .keyDown, key: 8, flags: rightCommand, at: 1)) // C
        #expect(!send(session, .keyDown, flags: rightCommand, at: 2))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testSuppressedRepeatAndKeyUpStayPairedAfterCommandRelease() async {
        let session = Session()
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        #expect(send(session, .keyDown, flags: rightCommand, at: 1.1, repeatKey: true))
        #expect(!send(session, .flagsChanged, key: 54, at: 2))
        session.monitor.setRecordingState(active: false, handsFree: false)
        session.settings.protectRecordingFromSpace = false
        session.monitor.refreshConfiguration()
        #expect(send(session, .keyDown, at: 2.1, repeatKey: true))
        #expect(send(session, .keyUp, at: 2.2))
        #expect(!send(session, .keyDown, at: 3))
        #expect(!send(session, .keyUp, at: 3.1))
        await drainEvents()
        #expect(session.events == [.pressed, .releasedAfterHold(duration: 2)])
    }

    @Test func testRepeatThatStartedOutsideProtectionIsNotCaptured() async {
        let session = Session()
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 1, repeatKey: true))
    }

    @Test func testToggleChangesTapModeWhileIdle() async {
        let session = Session(protection: false)
        #expect(session.driver.installedModes == [.listenOnly])
        session.settings.protectRecordingFromSpace = true
        session.monitor.refreshConfiguration()
        #expect(session.driver.installedModes == [.listenOnly, .defaultTap])
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        #expect(send(session, .keyUp, flags: rightCommand, at: 1.1))
        #expect(!send(session, .flagsChanged, key: 54, at: 2))
        session.settings.protectRecordingFromSpace = false
        session.monitor.refreshConfiguration()
        #expect(session.driver.installedModes == [.listenOnly, .defaultTap, .listenOnly])
    }

    @Test func testHandsFreeTypingAndEscapeRemainUnchanged() async {
        let session = Session()
        session.monitor.setRecordingState(active: true, handsFree: true)
        #expect(!send(session, .keyDown, at: 0))
        #expect(!send(session, .keyDown, key: 53, at: 1))
        await drainEvents()
        #expect(session.events == [.aborted])
    }

    @Test func testCommandSpaceInHandsFreeModeRemainsShortcut() async {
        let session = Session()
        session.monitor.setRecordingState(active: true, handsFree: true)
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 1))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testTapStillStartsHandsFreeGesture() async {
        let session = Session()
        press(session)
        #expect(!send(session, .flagsChanged, key: 54, at: 0.1))
        await drainEvents()
        #expect(session.events == [.pressed, .tapped])
    }

    @Test func testStopClearsPendingSpaceSuppression() async {
        let session = Session()
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        session.monitor.stop()
        #expect(!send(session, .keyDown, at: 2))
        #expect(!send(session, .keyUp, at: 2.1))
    }

    @Test func testCapturedSpaceSurvivesBothTapDisableNotifications() async {
        for interruption in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
            let session = Session()
            press(session)
            #expect(send(session, .keyDown, flags: rightCommand, at: 1))
            #expect(!send(session, interruption, flags: rightCommand, at: 1.1))
            #expect(send(session, .keyDown, flags: rightCommand, at: 1.2, repeatKey: true))
            #expect(send(session, .keyUp, flags: rightCommand, at: 1.3))
            #expect(session.driver.reenableCount == 1)
            await drainEvents()
            #expect(session.events == [.pressed])
        }
    }

    @Test func testFreshSpaceRecoversFromMissingKeyUp() async {
        let session = Session()
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        #expect(!send(session, .flagsChanged, key: 54, at: 2))
        session.monitor.setRecordingState(active: false, handsFree: false)
        #expect(!send(session, .keyDown, at: 3))
        #expect(!send(session, .keyUp, at: 3.1))
    }

    @Test func testTapRecoveryReconcilesMissedCommandRelease() async {
        let session = Session()
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        #expect(!send(session, .tapDisabledByTimeout, at: 1.1))
        #expect(send(session, .keyUp, at: 2))
        #expect(!send(session, .keyDown, at: 3))
        await drainEvents()
        #expect(session.events == [.pressed, .releasedAfterHold(duration: 2)])
    }

    @Test func testDisablingWaitsUntilCapturedSpaceAndCommandAreReleased() async {
        let session = Session()
        press(session)
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        session.settings.protectRecordingFromSpace = false
        session.monitor.refreshConfiguration()
        #expect(session.driver.installedModes == [.defaultTap])
        #expect(session.monitor.configurationMessage != nil)
        #expect(!send(session, .flagsChanged, key: 54, at: 2))
        session.driver.flush()
        #expect(session.driver.installedModes == [.defaultTap])
        #expect(send(session, .keyDown, at: 2.1, repeatKey: true))
        #expect(send(session, .keyUp, at: 2.2))
        #expect(session.driver.installedModes == [.defaultTap])
        session.driver.flush()
        #expect(session.driver.installedModes == [.defaultTap, .listenOnly])
        #expect(session.monitor.configurationMessage == nil)
        #expect(!send(session, .keyDown, at: 3))
        await drainEvents()
        #expect(session.events == [.pressed, .releasedAfterHold(duration: 2)])
    }

    @Test func testEnablingWaitsForCurrentPassiveGestureWithoutResettingIt() async {
        let session = Session(protection: false)
        press(session)
        session.settings.protectRecordingFromSpace = true
        session.monitor.refreshConfiguration()
        #expect(session.driver.installedModes == [.listenOnly])
        #expect(!send(session, .flagsChanged, key: 54, at: 1))
        session.driver.flush()
        #expect(session.driver.installedModes == [.listenOnly, .defaultTap])
        await drainEvents()
        #expect(session.events == [.pressed, .releasedAfterHold(duration: 1)])
    }

    @Test func testFailedActiveInstallKeepsPassiveDictationAndShowsError() async {
        let session = Session(protection: false)
        session.driver.failActive = true
        session.settings.protectRecordingFromSpace = true
        session.monitor.refreshConfiguration()
        #expect(session.monitor.isRunning)
        #expect(session.monitor.configurationMessage != nil)
        #expect(session.driver.removalCount == 0)
        press(session)
        #expect(!send(session, .keyDown, flags: rightCommand, at: 1))
        await drainEvents()
        #expect(session.events == [.pressed, .aborted])
    }

    @Test func testOffClearsPreviousProtectionError() async {
        let session = Session(protection: false)
        session.driver.failActive = true
        session.settings.protectRecordingFromSpace = true
        session.monitor.refreshConfiguration()
        #expect(session.monitor.configurationMessage != nil)
        session.settings.protectRecordingFromSpace = false
        session.monitor.refreshConfiguration()
        #expect(session.monitor.configurationMessage == nil)
        #expect(session.monitor.isRunning)
    }

    @Test func testFailedPassiveReplacementDoesNotLeaveActiveInterceptionOn() async {
        let session = Session()
        session.driver.failPassive = true
        session.settings.protectRecordingFromSpace = false
        session.monitor.refreshConfiguration()
        #expect(!session.monitor.isRunning)
        #expect(session.driver.removalCount == 1)
        #expect(session.monitor.configurationMessage != nil)
    }

    @Test func testPermissionReinstallPreservesHeldGesture() async {
        let session = Session()
        press(session)
        session.monitor.refreshConfiguration(forceReinstall: true)
        #expect(session.driver.installedModes == [.defaultTap])
        #expect(send(session, .keyDown, flags: rightCommand, at: 1))
        #expect(send(session, .keyUp, flags: rightCommand, at: 1.1))
        #expect(!send(session, .flagsChanged, key: 54, at: 2))
        session.driver.flush()
        #expect(session.driver.installedModes == [.defaultTap, .defaultTap])
        await drainEvents()
        #expect(session.events == [.pressed, .releasedAfterHold(duration: 2)])
    }

    @Test func testPendingReconfigurationCannotResurrectStoppedMonitor() async {
        let session = Session()
        press(session)
        session.settings.protectRecordingFromSpace = false
        session.monitor.refreshConfiguration()
        #expect(!send(session, .flagsChanged, key: 54, at: 1))
        session.monitor.stop()
        session.driver.flush()
        #expect(!session.monitor.isRunning)
        #expect(session.driver.installedModes == [.defaultTap])
    }

    @Test func testCoordinatorPublishesRecordingStateAfterPressedDelivery() async {
        let session = Session()
        var monitor: RightCommandMonitor!
        var events: [HotkeyEvent] = []
        monitor = RightCommandMonitor(settings: session.settings, driver: FakeTap()) { event in
            events.append(event)
            if event == .pressed { monitor.setRecordingState(active: true, handsFree: false) }
        }
        #expect(monitor.start())
        let command = CGEvent(keyboardEventSource: nil, virtualKey: 54, keyDown: true)!
        command.type = .flagsChanged
        command.flags = rightCommand
        command.timestamp = 10_000_000_000
        #expect(!monitor.handle(type: .flagsChanged, event: command))
        await drainEvents()
        let space = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)!
        space.flags = rightCommand
        space.timestamp = 11_000_000_000
        #expect(monitor.handle(type: .keyDown, event: space))
        #expect(events == [.pressed])
        monitor.stop()
        monitor = nil
    }

    @Test func testKeyboardLoopWorksWhileMainThreadWaits() {
        let loop = KeyboardEventLoop()
        #expect(loop.sync { !Thread.isMainThread })
        #expect(loop.sync { loop.sync { !Thread.isMainThread } })
        let done = DispatchSemaphore(value: 0)
        loop.enqueue { done.signal() }
        // The main actor is blocked here; servicing keyboard work must not depend on it.
        #expect(done.wait(timeout: .now() + 1) == .success)
    }
}
