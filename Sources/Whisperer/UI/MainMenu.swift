import AppKit

/// Installs a minimal main menu.
///
/// An `.accessory` app never shows a menu bar, so it is tempting to skip this — but
/// AppKit routes ⌘X/⌘C/⌘V/⌘Z through the main menu's key equivalents before they
/// reach the focused text field. Without an Edit menu, paste silently does nothing
/// in every text field the app owns.
enum MainMenu {
    @MainActor
    static func install() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        appItem.submenu = makeAppMenu()

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        editItem.submenu = makeEditMenu()

        NSApp.mainMenu = mainMenu
    }

    private static func makeAppMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            withTitle: "История диктовок…",
            action: #selector(AppDelegate.showHistory),
            keyEquivalent: "y"
        )
        menu.addItem(
            withTitle: "Настройки…",
            action: #selector(AppDelegate.showSettings),
            keyEquivalent: ","
        )
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Скрыть Whisperer",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        menu.addItem(
            withTitle: "Выйти",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        return menu
    }

    private static func makeEditMenu() -> NSMenu {
        let menu = NSMenu(title: "Правка")

        // These stay unbound (target == nil) on purpose: AppKit walks the responder chain
        // and delivers them to whatever currently has focus.
        // `undo:`/`redo:` live on NSUndoManager's informal protocol, hence the raw selectors.
        menu.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")

        let redo = NSMenuItem(title: "Повторить", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(redo)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        return menu
    }
}
