import AppKit
import Darwin

// Only the state contract is needed; the recorder and hotkey monitor are not linked.
enum DictationState: Equatable {
    case idle
    case recording(handsFree: Bool)
    case transcribing
    case error(String)
}

final class ProbePanel: NSPanel {
    static weak var latest: ProbePanel?
    var orderOutCount = 0

    override func orderFrontRegardless() {
        Self.latest = self
        setFrameOrigin(NSPoint(x: -20000, y: -20000))
        super.orderFrontRegardless()
    }

    override func orderOut(_ sender: Any?) {
        orderOutCount += 1
        super.orderOut(sender)
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(description: message) }
}

@MainActor
private func waitUntil(_ message: String, timeout: Duration = .seconds(2),
                       condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition() {
        if ContinuousClock.now >= deadline { throw Failure(description: message) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private enum Scenario: String, CaseIterable {
    case earlyFade = "restart-during-early-fade"
    case lateFade = "restart-during-late-fade"
    case beforeFade = "restart-before-fade"
    case errorFade = "restart-during-error-fade"
    case normalHide = "normal-idle-hide"
    case stuckSpace = "recover-panel-pinned-to-other-space"
}

// Private WindowServer calls, used only to put the panel into the broken state seen in
// the field: pinned to one inactive Space despite `.canJoinAllSpaces`.
private typealias CGSConnection = Int32
@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> CGSConnection
@_silgen_name("CGSGetActiveSpace") private func CGSGetActiveSpace(_ cid: CGSConnection) -> Int
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ cid: CGSConnection, _ mask: Int32, _ windows: CFArray) -> CFArray
@_silgen_name("CGSCopyManagedDisplaySpaces") private func CGSCopyManagedDisplaySpaces(_ cid: CGSConnection) -> CFArray
@_silgen_name("CGSAddWindowsToSpaces")
private func CGSAddWindowsToSpaces(_ cid: CGSConnection, _ windows: CFArray, _ spaces: CFArray)
@_silgen_name("CGSRemoveWindowsFromSpaces")
private func CGSRemoveWindowsFromSpaces(_ cid: CGSConnection, _ windows: CFArray, _ spaces: CFArray)

/// Returns false when there is no second user Space to pin the panel to.
@MainActor
private func pinToInactiveSpace(_ panel: NSPanel) -> Bool {
    let cid = CGSMainConnectionID()
    let active = CGSGetActiveSpace(cid)
    let displays = CGSCopyManagedDisplaySpaces(cid) as? [[String: Any]] ?? []
    let userSpaces = displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
        .filter { ($0["type"] as? Int) == 0 }
        .compactMap { $0["ManagedSpaceID"] as? Int }
    guard let target = userSpaces.first(where: { $0 != active }) else { return false }
    let windows = [panel.windowNumber] as CFArray
    let current = CGSCopySpacesForWindows(cid, 7, windows) as? [Int] ?? []
    CGSAddWindowsToSpaces(cid, windows, [target] as CFArray)
    CGSRemoveWindowsFromSpaces(cid, windows, current.filter { $0 != target } as CFArray)
    return true
}

@MainActor
private func spaces(of panel: NSPanel) -> [Int] {
    CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [panel.windowNumber] as CFArray) as? [Int] ?? []
}

private struct Skipped: Error {}

@MainActor
private func run(_ scenario: Scenario) async throws {
    let overlay = OverlayWindow()
    overlay.apply(.recording(handsFree: false))
    guard let panel = ProbePanel.latest else { throw Failure(description: "panel was not shown") }
    defer { panel.orderOut(nil) }
    try await waitUntil("initial recording never became visible") {
        panel.isVisible && panel.alphaValue > 0.99
    }

    if scenario == .stuckSpace {
        overlay.apply(.idle)
        try await waitUntil("idle did not hide the window") { !panel.isVisible }
        guard pinToInactiveSpace(panel) else { throw Skipped() }
        // Fails here, not in the production check, if a later macOS ignores the pin.
        try require(spaces(of: panel).count == 1 && !spaces(of: panel).contains(CGSGetActiveSpace(CGSMainConnectionID())),
                    "test setup could not pin the panel to an inactive Space: \(spaces(of: panel))")
        overlay.apply(.recording(handsFree: false))
        guard let shown = ProbePanel.latest else { throw Failure(description: "no panel shown") }
        defer { shown.orderOut(nil) }
        try require(shown !== panel, "stuck panel was reused instead of rebuilt")
        try require(shown.isOnActiveSpace && shown.isVisible,
                    "rebuilt panel is not on the active Space")
        // WindowServer reports Space membership of a new window with a short delay.
        try await waitUntil("rebuilt panel never joined the active Space: \(spaces(of: shown))") {
            spaces(of: shown).contains(CGSGetActiveSpace(CGSMainConnectionID()))
        }
        try await waitUntil("rebuilt panel never became opaque") { shown.alphaValue > 0.99 }
        return
    }

    overlay.apply(scenario == .errorFade ? .error("test error") : .idle)
    if scenario == .normalHide {
        try await waitUntil("idle did not hide the window") { !panel.isVisible }
        try require(panel.orderOutCount > 0, "idle never ordered the window out")
        return
    }

    if scenario == .beforeFade {
        // Same main-actor turn: the 150 ms delayed hide cannot have started.
        try require(panel.isVisible && panel.alphaValue > 0.99, "unexpected early hide")
    } else {
        let threshold = scenario == .lateFade ? 0.4 : 0.85
        try await waitUntil("did not observe the requested in-flight fade",
                            timeout: scenario == .errorFade ? .seconds(6) : .seconds(2)) {
            panel.alphaValue < threshold
        }
        // A completed fade must fail this test, not masquerade as an overlap.
        try require(panel.isVisible && panel.alphaValue > 0 && panel.alphaValue < 0.9,
                    "missed fade overlap: visible=\(panel.isVisible), alpha=\(panel.alphaValue)")
        print("  overlap alpha=\(panel.alphaValue)")
    }

    let previousOrderOutCount = panel.orderOutCount
    overlay.apply(.recording(handsFree: true))
    // Wait beyond both fade durations so an old completion has time to arrive.
    try await Task.sleep(for: .milliseconds(500))
    try require(panel.isVisible && panel.alphaValue > 0.99,
                "new recording was hidden: visible=\(panel.isVisible), alpha=\(panel.alphaValue)")
    try require(panel.orderOutCount == previousOrderOutCount,
                "window was ordered out after the new recording")
}

@MainActor
private func start() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        var failures = 0
        var skipped = 0
        for scenario in Scenario.allCases {
            do {
                try await run(scenario)
                print("PASS \(scenario.rawValue)")
            } catch is Skipped {
                skipped += 1
                print("SKIP \(scenario.rawValue): needs a second desktop Space")
            } catch {
                failures += 1
                print("FAIL \(scenario.rawValue): \(error)")
            }
        }
        let passed = Scenario.allCases.count - failures - skipped
        print("\(passed)/\(Scenario.allCases.count) AppKit scenarios passed, \(skipped) skipped")
        exit(failures == 0 ? 0 : 1)
    }
    app.run()
}

MainActor.assumeIsolated { start() }
