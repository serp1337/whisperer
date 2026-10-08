import CoreGraphics
import Foundation

protocol KeyboardEventTapDriving: AnyObject {
    func sync<T>(_ work: @escaping () -> T) -> T
    func enqueue(_ work: @escaping () -> Void)
    func install(options: CGEventTapOptions,
                 handler: @escaping (CGEventType, CGEvent) -> Bool) -> Bool
    func reenable()
    func remove()
}

/// A serial run loop that never waits on the main queue.
final class KeyboardEventLoop {
    private final class Context {
        let ready = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        var loop: CFRunLoop!

        func run() {
            loop = CFRunLoopGetCurrent()
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(nil, 0, &context)!
            CFRunLoopAddSource(loop, keepAlive, .defaultMode)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, keepAlive, .defaultMode)
            finished.signal()
        }
    }

    private let context = Context()
    private let thread: Thread

    init() {
        let context = self.context
        thread = Thread { context.run() }
        thread.name = "Whisperer keyboard events"
        thread.qualityOfService = .userInteractive
        thread.start()
        context.ready.wait()
    }

    func enqueue(_ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(context.loop, CFRunLoopMode.defaultMode.rawValue, work)
        CFRunLoopWakeUp(context.loop)
    }

    func sync<T>(_ work: @escaping () -> T) -> T {
        if Thread.current === thread { return work() }
        let done = DispatchSemaphore(value: 0)
        var result: T!
        enqueue {
            result = work()
            done.signal()
        }
        done.wait()
        return result
    }

    deinit {
        let loop = context.loop!
        if Thread.current === thread {
            CFRunLoopStop(loop)
        } else {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopWakeUp(loop)
            context.finished.wait()
        }
    }
}

/// Tap creation, replacement and callbacks all run on the keyboard loop.
final class KeyboardEventTap: KeyboardEventTapDriving {
    private let loop = KeyboardEventLoop()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var handler: ((CGEventType, CGEvent) -> Bool)?

    func sync<T>(_ work: @escaping () -> T) -> T { loop.sync(work) }
    func enqueue(_ work: @escaping () -> Void) { loop.enqueue(work) }

    func install(options: CGEventTapOptions,
                 handler: @escaping (CGEventType, CGEvent) -> Bool) -> Bool {
        let mask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        guard let candidate = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: options,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let driver = Unmanaged<KeyboardEventTap>.fromOpaque(context).takeUnretainedValue()
                if driver.handler?(type, event) == true { return nil }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        CGEvent.tapEnable(tap: candidate, enable: false)
        guard let candidateSource = CFMachPortCreateRunLoopSource(nil, candidate, 0) else {
            CFMachPortInvalidate(candidate)
            return false
        }
        remove()
        self.handler = handler
        tap = candidate
        source = candidateSource
        CFRunLoopAddSource(CFRunLoopGetCurrent(), candidateSource, .defaultMode)
        CGEvent.tapEnable(tap: candidate, enable: true)
        return true
    }

    func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    func remove() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
        tap = nil
        source = nil
        handler = nil
    }

    deinit {
        let tap = self.tap
        let source = self.source
        loop.sync {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
        }
    }
}
