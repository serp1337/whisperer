import AppKit
import CoreGraphics

private let kVKANSI_V: CGKeyCode = 9

/// Delivers transcribed text to whatever app the user is typing in.
///
/// Pasting beats synthesising keystrokes: it is one event instead of hundreds, it
/// survives non-Latin text and autocomplete, and it lands in the right place in
/// editors that debounce input.
enum TextInjector {
    enum Delivery {
        case pasted
        /// Text is on the clipboard but could not be pasted — the user has to press ⌘V.
        case copiedOnly(reason: String?)
    }

    @discardableResult
    static func deliver(_ text: String) -> Delivery {
        switch Settings.shared.outputMode {
        case .clipboardOnly:
            copyToClipboard(text)
            return .copiedOnly(reason: nil)
        case .pasteIntoFocusedApp:
            // Posting a synthetic ⌘V needs Accessibility. Without it the event is dropped
            // silently, so leave the text on the clipboard and say so rather than
            // letting a finished transcript evaporate.
            guard RightCommandMonitor.hasAccessibilityPermission else {
                copyToClipboard(text)
                return .copiedOnly(reason: "Текст в буфере — для автовставки нужен универсальный доступ")
            }
            paste(text)
            return .pasted
        }
    }

    /// Community convention (Maccy, Paste, Raycast, Alfred, …): an item carrying this type
    /// is kept out of clipboard history. Dictation is exactly the kind of content that
    /// should not accumulate in a searchable log on disk.
    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    static func copyToClipboard(_ text: String) {
        write(text, to: NSPasteboard.general)
    }

    /// Writes the transcript, marking it concealed when the user wants dictation kept out
    /// of clipboard managers.
    @discardableResult
    private static func write(_ text: String, to pasteboard: NSPasteboard) -> Int {
        let generation = pasteboard.clearContents()

        guard Settings.shared.concealFromClipboardHistory else {
            pasteboard.setString(text, forType: .string)
            return generation
        }

        // Both types must live on one item, otherwise the marker applies to a different
        // item than the text and history managers ignore it.
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: concealedType)
        pasteboard.writeObjects([item])
        return generation
    }

    static func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        let snapshot = Settings.shared.restoreClipboard ? clipboardSnapshot(pasteboard) : nil
        let generation = write(text, to: pasteboard)

        // Give the pasteboard server a beat to publish before the target app reads it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            sendCommandV()

            guard let snapshot else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                // Don't clobber something the user copied in the meantime. `clearContents()`
                // already bumped the count; `setString` does not, so an unchanged count
                // means our transcript is still the top item.
                guard pasteboard.changeCount == generation else { return }
                restore(snapshot, to: pasteboard)
            }
        }
    }

    // MARK: - Synthetic ⌘V

    private static func sendCommandV() {
        // `.privateState` keeps the synthetic ⌘ out of the real keyboard state, so a
        // modifier the user is still holding cannot turn this into ⌘⇧V or similar.
        let source = CGEventSource(stateID: .privateState)
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitLocalKeyboardEvents],
            state: .eventSuppressionStateSuppressionInterval
        )

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: kVKANSI_V, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: kVKANSI_V, keyDown: false)
        else { return }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }

    // MARK: - Clipboard preservation

    private struct ClipboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    private static func clipboardSnapshot(_ pasteboard: NSPasteboard) -> ClipboardSnapshot? {
        guard let items = pasteboard.pasteboardItems else { return nil }
        let copied = items.map { item -> [NSPasteboard.PasteboardType: Data] in
            var payload: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { payload[type] = data }
            }
            return payload
        }
        return copied.isEmpty ? nil : ClipboardSnapshot(items: copied)
    }

    private static func restore(_ snapshot: ClipboardSnapshot, to pasteboard: NSPasteboard) {
        let items = snapshot.items.map { payload -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in payload { item.setData(data, forType: type) }
            return item
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }
}
