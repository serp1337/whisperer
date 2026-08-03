import AppKit
import SwiftUI

@MainActor
final class HistoryWindowController {
    static let shared = HistoryWindowController()

    private var window: NSWindow?

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: HistoryView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "История диктовок"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 620, height: 520))
        window.minSize = NSSize(width: 460, height: 320)
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private struct HistoryView: View {
    @ObservedObject private var store = TranscriptStore.shared
    @State private var query = ""
    @State private var selection: TranscriptRecord.ID?
    @State private var confirmingClear = false
    @State private var copiedID: TranscriptRecord.ID?

    private var visible: [TranscriptRecord] { store.search(query) }

    var body: some View {
        VStack(spacing: 0) {
            if let failure = store.loadFailure {
                banner(failure)
            }

            if store.records.isEmpty {
                empty
            } else {
                list
            }

            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 320)
        .searchable(text: $query, placement: .toolbar, prompt: "Поиск по тексту и приложению")
    }

    // MARK: - Pieces

    private func banner(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout)
            Spacer()
        }
        .padding(10)
        .background(.orange.opacity(0.12))
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.book.closed")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text(Settings.shared.keepHistory ? "Пока ничего не надиктовано" : "История выключена в настройках")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(visible) { record in
                row(record)
                    .tag(record.id)
                    .contextMenu {
                        Button("Скопировать") { copy(record) }
                        Button("Вставить в активное окно") { paste(record) }
                        Divider()
                        Button("Удалить", role: .destructive) { store.delete(record) }
                    }
            }
            .onDelete { offsets in
                store.delete(atOffsets: offsets, in: visible)
            }
        }
        .listStyle(.inset)
    }

    private func row(_ record: TranscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(record.text)
                .lineLimit(3)
                .textSelection(.enabled)

            HStack(spacing: 6) {
                Text(record.createdAt, format: .dateTime.day().month().hour().minute())
                if let application = record.application {
                    Text("·")
                    Text(application)
                }
                Text("·")
                Text("\(record.wordCount) сл.")
                Text("·")
                Text(String(format: "%.1f с", record.duration))

                Spacer()

                if copiedID == record.id {
                    Label("скопировано", systemImage: "checkmark")
                        .foregroundStyle(.green)
                } else {
                    Button {
                        copy(record)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Скопировать в буфер")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private var footer: some View {
        HStack {
            Text(footerSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Очистить историю", role: .destructive) { confirmingClear = true }
                .disabled(store.records.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .confirmationDialog(
            "Удалить всю историю?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Удалить безвозвратно", role: .destructive) { store.deleteAll() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Файл истории и ключ шифрования будут удалены. Восстановить записи будет нельзя.")
        }
    }

    private var footerSummary: String {
        let total = store.records.count
        if query.isEmpty {
            return "\(total) \(plural(total)) · хранится локально, в зашифрованном виде"
        }
        return "Найдено \(visible.count) из \(total)"
    }

    private func plural(_ count: Int) -> String {
        let mod10 = count % 10, mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "запись" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "записи" }
        return "записей"
    }

    // MARK: - Actions

    private func copy(_ record: TranscriptRecord) {
        TextInjector.copyToClipboard(record.text)
        copiedID = record.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedID == record.id { copiedID = nil }
        }
    }

    /// Hides our window first — otherwise the synthetic ⌘V lands in this list.
    private func paste(_ record: TranscriptRecord) {
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            TextInjector.paste(record.text)
        }
    }
}
