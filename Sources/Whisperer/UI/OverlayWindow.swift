import AppKit
import os

// Declared here rather than through `Log` so test-overlay.sh can compile this file alone.
private let overlayLog = Logger(subsystem: "com.serp1337.whisperer", category: "app")

/// A small non-activating HUD near the bottom of the active screen that shows whether
/// the mic is hot, how loud you are, and what went wrong.
@MainActor
final class OverlayWindow {
    private var panel: NSPanel
    private let contentView: OverlayContentView
    private var hideWork: DispatchWorkItem?
    private var presentationID = UUID()

    init() {
        contentView = OverlayContentView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        panel = Self.makePanel(contentView: contentView)
    }

    private static func makePanel(contentView: NSView) -> NSPanel {
        let panel = NSPanel(
            contentRect: contentView.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = contentView
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        return panel
    }

    func apply(_ state: DictationState) {
        presentationID = UUID()
        hideWork?.cancel()
        hideWork = nil

        switch state {
        case .idle:
            hide(after: 0.15)
        case .recording(let handsFree):
            contentView.configure(
                title: handsFree ? "Запись — нажмите ⌘ ещё раз" : "Запись — отпустите ⌘",
                tint: .systemRed,
                showsMeter: true
            )
            show()
        case .transcribing:
            contentView.configure(title: "Распознаю…", tint: .systemBlue, showsMeter: false)
            show()
        case .error(let message):
            contentView.configure(title: message, tint: .systemOrange, showsMeter: false)
            show()
            hide(after: 4)
        }
    }

    func update(level: Float) {
        contentView.update(level: level)
    }

    // MARK: - Presentation

    private func show() {
        reposition()
        panel.orderFrontRegardless()
        if !panel.isOnActiveSpace {
            // WindowServer sometimes drops `.canJoinAllSpaces` and pins the panel to one
            // Space: it then fades in on a Space the user is not looking at. Changing the
            // collection behavior does not undo that, so the panel is rebuilt.
            overlayLog.error("HUD panel stuck off the active Space, rebuilding it")
            rebuildPanel()
            overlayLog.info("HUD panel rebuilt, on active Space now: \(self.panel.isOnActiveSpace, privacy: .public)")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func hide(after delay: TimeInterval) {
        let presentationID = self.presentationID
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.presentationID == presentationID else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                self.panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                // AppKit invokes completion on main, including for cancelled animations.
                MainActor.assumeIsolated {
                    guard let self, self.presentationID == presentationID else { return }
                    self.panel.orderOut(nil)
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func rebuildPanel() {
        let stale = panel
        stale.orderOut(nil)
        stale.contentView = nil
        panel = Self.makePanel(contentView: contentView)
        reposition()
        panel.orderFrontRegardless()
    }

    private func reposition() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }

        let size = contentView.fittingSize
        panel.setContentSize(size)
        panel.setFrameOrigin(NSPoint(
            x: frame.midX - size.width / 2,
            y: frame.minY + 120
        ))
    }
}

// MARK: - Content

private final class OverlayContentView: NSView {
    private let backdrop = NSVisualEffectView()
    private let label = NSTextField(labelWithString: "")
    private let meter = LevelMeterView()
    private let dot = NSView()

    private var showsMeter = true
    private var meterHeight: NSLayoutConstraint!
    private var meterSpacing: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func setup() {
        wantsLayer = true

        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 14
        backdrop.layer?.cornerCurve = .continuous
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 3
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Lets a long error message wrap into extra height instead of one endless line.
        label.preferredMaxLayoutWidth = 340

        meter.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dot)
        addSubview(label)
        addSubview(meter)

        // Collapsing these two instead of just hiding the meter keeps the panel from
        // fighting its own constraints when it shrinks to the single-line layout.
        meterHeight = meter.heightAnchor.constraint(equalToConstant: 14)
        meterSpacing = meter.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8)

        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            dot.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),

            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 11),

            meter.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            meter.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            meterSpacing,
            meterHeight,
            meter.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
        ])

        widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
    }

    func configure(title: String, tint: NSColor, showsMeter: Bool) {
        label.stringValue = title
        dot.layer?.backgroundColor = tint.cgColor
        meter.tint = tint
        meter.isHidden = !showsMeter
        self.showsMeter = showsMeter
        meterHeight.constant = showsMeter ? 14 : 0
        meterSpacing.constant = showsMeter ? 8 : 0
        if !showsMeter { meter.reset() }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func update(level: Float) {
        guard showsMeter else { return }
        meter.update(level: level)
    }
}

/// Twenty bars whose heights trail the incoming level, so the HUD looks alive while
/// you talk instead of freezing on a single number.
private final class LevelMeterView: NSView {
    var tint: NSColor = .systemRed { didSet { needsDisplay = true } }

    private var bars = [CGFloat](repeating: 0.06, count: 20)

    func reset() {
        bars = [CGFloat](repeating: 0.06, count: bars.count)
        needsDisplay = true
    }

    func update(level: Float) {
        bars.removeFirst()
        // Emphasise the top of the range: speech mostly lives above the noise floor.
        let shaped = CGFloat(pow(level, 0.65))
        bars.append(max(0.06, min(1, shaped)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !bars.isEmpty else { return }
        let spacing: CGFloat = 3
        let totalSpacing = spacing * CGFloat(bars.count - 1)
        let barWidth = max(1, (bounds.width - totalSpacing) / CGFloat(bars.count))

        for (index, value) in bars.enumerated() {
            let height = max(2, bounds.height * value)
            let rect = NSRect(
                x: CGFloat(index) * (barWidth + spacing),
                y: (bounds.height - height) / 2,
                width: barWidth,
                height: height
            )
            let path = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2)
            tint.withAlphaComponent(0.35 + 0.65 * value).setFill()
            path.fill()
        }
    }
}
