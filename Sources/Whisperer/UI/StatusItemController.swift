import AppKit

@MainActor
final class StatusItemController {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let statusEntry = NSMenuItem(title: "Готов", action: nil, keyEquivalent: "")
    private let copyEntry = NSMenuItem(
        title: "Скопировать последний текст",
        action: #selector(copyLast),
        keyEquivalent: "c"
    )
    private let permissionEntry = NSMenuItem(
        title: "⚠︎ Не выданы доступы",
        action: #selector(openSettings),
        keyEquivalent: ""
    )

    init() {
        buildMenu()
        apply(.idle)
        refreshPermissionEntry()
    }

    private func buildMenu() {
        statusEntry.isEnabled = false
        menu.addItem(statusEntry)

        permissionEntry.target = self
        menu.addItem(permissionEntry)

        menu.addItem(.separator())

        copyEntry.target = self
        copyEntry.isEnabled = false
        menu.addItem(copyEntry)

        let history = NSMenuItem(title: "История диктовок…", action: #selector(openHistory), keyEquivalent: "y")
        history.target = self
        menu.addItem(history)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let quit = NSMenuItem(title: "Выйти", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    func apply(_ state: DictationState) {
        guard let button = statusItem.button else { return }

        let symbol: String
        let description: String
        var tint: NSColor?

        switch state {
        case .idle:
            symbol = "mic"
            description = "Готов — зажмите правый ⌘"
        case .recording(let handsFree):
            symbol = "mic.fill"
            description = handsFree ? "Запись (без рук)" : "Запись"
            tint = .systemRed
        case .transcribing:
            symbol = "waveform"
            description = "Распознаю…"
            tint = .systemBlue
        case .error(let message):
            symbol = "exclamationmark.triangle.fill"
            description = message
            tint = .systemOrange
        }

        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = tint == nil
        button.image = image
        button.contentTintColor = tint

        statusEntry.title = description
        refreshPermissionEntry()
    }

    func setLastTranscript(_ text: String) {
        copyEntry.isEnabled = true
        let preview = text.count > 40 ? String(text.prefix(40)) + "…" : text
        copyEntry.title = "Скопировать: \(preview)"
    }

    /// The retained transcript expired — drop the preview too, it is the same content.
    func clearLastTranscript() {
        copyEntry.isEnabled = false
        copyEntry.title = "Скопировать последний текст"
    }

    private func refreshPermissionEntry() {
        let missing = !RightCommandMonitor.hasAllPermissions
        permissionEntry.isHidden = !missing
        guard missing else { return }
        permissionEntry.title = RightCommandMonitor.hasInputMonitoringPermission
            ? "⚠︎ Нужен универсальный доступ"
            : "⚠︎ Нужен мониторинг ввода"
    }

    // MARK: - Actions

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func openHistory() {
        HistoryWindowController.shared.show()
    }

    @objc private func openAccessibility() {
        RightCommandMonitor.requestAccessibilityPermission()
        RightCommandMonitor.openAccessibilitySettings()
    }

    @objc private func copyLast() {
        guard let text = DictationController.shared.lastTranscript else { return }
        TextInjector.copyToClipboard(text)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
