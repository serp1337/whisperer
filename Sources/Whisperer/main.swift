import AppKit

// Top-level code in main.swift already runs on the main thread; `assumeIsolated`
// just tells the concurrency checker that. The delegate is held in a global because
// `NSApplication.delegate` is a weak reference.
let delegate = MainActor.assumeIsolated { () -> AppDelegate in
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    return delegate
}

NSApplication.shared.run()
