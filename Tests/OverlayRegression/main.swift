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
}

@MainActor
private func run(_ scenario: Scenario) async throws {
    let overlay = OverlayWindow()
    overlay.apply(.recording(handsFree: false))
    guard let panel = ProbePanel.latest else { throw Failure(description: "panel was not shown") }
    defer { panel.orderOut(nil) }
    try await waitUntil("initial recording never became visible") {
        panel.isVisible && panel.alphaValue > 0.99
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
        for scenario in Scenario.allCases {
            do {
                try await run(scenario)
                print("PASS \(scenario.rawValue)")
            } catch {
                failures += 1
                print("FAIL \(scenario.rawValue): \(error)")
            }
        }
        print("\(Scenario.allCases.count - failures)/\(Scenario.allCases.count) AppKit scenarios passed")
        exit(failures == 0 ? 0 : 1)
    }
    app.run()
}

MainActor.assumeIsolated { start() }
