import AVFoundation
import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "Whisperer — настройки"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @State private var apiKey: String = Settings.shared.apiKey ?? ""
    @State private var model: TranscriptionModel = Settings.shared.model
    @State private var language: String = Settings.shared.language ?? ""
    @State private var prompt: String = Settings.shared.prompt
    @State private var outputMode: OutputMode = Settings.shared.outputMode
    @State private var playSounds: Bool = Settings.shared.playFeedbackSounds
    @State private var restoreClipboard: Bool = Settings.shared.restoreClipboard
    @State private var concealFromHistory: Bool = Settings.shared.concealFromClipboardHistory
    @State private var keepHistory: Bool = Settings.shared.keepHistory
    @State private var historyLimit: Int = Settings.shared.historyLimit
    @State private var holdThreshold: Double = Settings.shared.holdThreshold
    @State private var protectRecordingFromSpace: Bool = Settings.shared.protectRecordingFromSpace
    @State private var hotkeyConfigurationMessage: String?
    @State private var launchAtLogin: Bool = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?
    @State private var savedKeyConfirmation = false

    @State private var micAuthorized = AudioRecorder.microphoneAuthorization == .authorized
    @State private var axAuthorized = RightCommandMonitor.hasAccessibilityPermission
    @State private var inputMonitoringAuthorized = RightCommandMonitor.hasInputMonitoringPermission

    @State private var inputDeviceUID: String = Settings.shared.inputDeviceUID ?? ""
    @State private var inputDevices: [AudioInputDevice] = AudioDevices.inputs()
    @State private var systemDefaultInput: String? = AudioDevices.systemDefaultInputName()

    private let permissionTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private let languages: [(code: String, name: String)] = [
        ("", "Автоопределение"),
        ("ru", "Русский"),
        ("en", "English"),
        ("de", "Deutsch"),
        ("fr", "Français"),
        ("es", "Español"),
        ("it", "Italiano"),
        ("pt", "Português"),
        ("uk", "Українська"),
        ("pl", "Polski"),
        ("tr", "Türkçe"),
        ("zh", "中文"),
        ("ja", "日本語"),
        ("ko", "한국어"),
    ]

    var body: some View {
        Form {
            Section("Доступы") {
                permissionRow(
                    title: "Микрофон",
                    caption: "чтобы записывать голос",
                    granted: micAuthorized,
                    action: {
                        if AudioRecorder.microphoneAuthorization == .notDetermined {
                            AudioRecorder.requestMicrophonePermission { micAuthorized = $0 }
                        } else {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        }
                    }
                )
                permissionRow(
                    title: "Мониторинг ввода",
                    caption: "чтобы замечать нажатие правого ⌘",
                    granted: inputMonitoringAuthorized,
                    action: {
                        RightCommandMonitor.requestInputMonitoringPermission()
                        RightCommandMonitor.openInputMonitoringSettings()
                    }
                )
                permissionRow(
                    title: "Универсальный доступ",
                    caption: "чтобы обрабатывать горячую клавишу и вставлять текст",
                    granted: axAuthorized,
                    action: {
                        RightCommandMonitor.requestAccessibilityPermission()
                        RightCommandMonitor.openAccessibilitySettings()
                    }
                )
                if !micAuthorized || !axAuthorized || !inputMonitoringAuthorized {
                    Text("После выдачи доступа приложение подхватит его само — перезапуск не нужен. Если Whisperer уже есть в списке со старой сборкой, снимите галочку и поставьте заново.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Микрофон") {
                Picker("Записывать с", selection: $inputDeviceUID) {
                    Text("Системный по умолчанию").tag("")
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                    // Keeps the selection valid — and visible — when the chosen device is
                    // unplugged, instead of leaving the picker mysteriously blank.
                    if selectedDeviceMissing {
                        Text("Выбранный микрофон (не подключён)").tag(inputDeviceUID)
                    }
                }
                .onChange(of: inputDeviceUID) { _, newValue in
                    Settings.shared.inputDeviceUID = newValue.isEmpty ? nil : newValue
                }

                Text(inputDeviceCaption)
                    .font(.caption2)
                    .foregroundStyle(selectedDeviceMissing ? Color.orange : Color.secondary)
            }

            Section("OpenAI") {
                HStack(spacing: 6) {
                    SecureField("sk-…", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveKey)
                    Button {
                        pasteKeyFromClipboard()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .help("Вставить ключ из буфера обмена")
                }
                HStack {
                    Button("Сохранить ключ", action: saveKey)
                        .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    if savedKeyConfirmation {
                        Label("сохранён в Keychain", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    }
                    Spacer()
                }

                Picker("Модель", selection: $model) {
                    ForEach(TranscriptionModel.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .onChange(of: model) { _, newValue in Settings.shared.model = newValue }

                Picker("Язык", selection: $language) {
                    ForEach(languages, id: \.code) { entry in
                        Text(entry.name).tag(entry.code)
                    }
                }
                .onChange(of: language) { _, newValue in
                    Settings.shared.language = newValue.isEmpty ? nil : newValue
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Подсказка модели")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $prompt)
                        .font(.system(size: 12))
                        .frame(height: 54)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
                        .onChange(of: prompt) { _, newValue in Settings.shared.prompt = newValue }
                    Text("Имена, термины, написание — то, что модель часто путает.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Поведение") {
                Picker("Результат", selection: $outputMode) {
                    ForEach(OutputMode.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .onChange(of: outputMode) { _, newValue in Settings.shared.outputMode = newValue }

                Toggle("Возвращать прежний буфер обмена", isOn: $restoreClipboard)
                    .onChange(of: restoreClipboard) { _, newValue in Settings.shared.restoreClipboard = newValue }
                    .disabled(outputMode == .clipboardOnly)

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Не сохранять диктовки в истории буфера", isOn: $concealFromHistory)
                        .onChange(of: concealFromHistory) { _, newValue in
                            Settings.shared.concealFromClipboardHistory = newValue
                        }
                    Text("Помечает текст меткой, которую уважают Raycast, Maccy, Paste и Alfred. На Universal Clipboard не влияет.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Toggle("Звуковые сигналы", isOn: $playSounds)
                    .onChange(of: playSounds) { _, newValue in Settings.shared.playFeedbackSounds = newValue }

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Защищать запись от случайного Space", isOn: $protectRecordingFromSpace)
                        .onChange(of: protectRecordingFromSpace) { _, newValue in
                            Settings.shared.protectRecordingFromSpace = newValue
                            DictationController.shared.refreshHotkeyConfiguration()
                            hotkeyConfigurationMessage = DictationController.shared.hotkeyConfigurationMessage
                        }
                    Text("При удержании правого ⌘ дольше заданного порога Space не открывает Spotlight и не отменяет запись. Быстрый ⌘ + Space и левый ⌘ работают как обычно. При смене настройки отпустите ⌘ и Space.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let hotkeyConfigurationMessage {
                    Text(hotkeyConfigurationMessage)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Запускать при входе в систему", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, newValue in
                            if let error = LaunchAtLogin.set(newValue) {
                                launchAtLoginError = error.localizedDescription
                                launchAtLogin = LaunchAtLogin.isEnabled
                            } else {
                                launchAtLoginError = nil
                            }
                        }
                    if let launchAtLoginError {
                        Text(launchAtLoginError)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Slider(value: $holdThreshold, in: 0.15...1.0, step: 0.05) {
                        Text("Порог удержания")
                    } minimumValueLabel: {
                        Text("0,15")
                    } maximumValueLabel: {
                        Text("1,0")
                    }
                    .onChange(of: holdThreshold) { _, newValue in
                        Settings.shared.holdThreshold = newValue
                        DictationController.shared.refreshHotkeyConfiguration()
                    }
                    Text(String(format: "Нажатие короче %.2f с включает режим «без рук».", holdThreshold))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("История") {
                Toggle("Хранить историю диктовок", isOn: $keepHistory)
                    .onChange(of: keepHistory) { _, newValue in Settings.shared.keepHistory = newValue }

                Picker("Сколько хранить", selection: $historyLimit) {
                    Text("100 последних").tag(100)
                    Text("500 последних").tag(500)
                    Text("2000 последних").tag(2000)
                    Text("Без ограничения").tag(0)
                }
                .disabled(!keepHistory)
                .onChange(of: historyLimit) { _, newValue in
                    Settings.shared.historyLimit = newValue
                    TranscriptStore.shared.applyRetentionLimit()
                }

                HStack {
                    Button("Открыть историю…") { HistoryWindowController.shared.show() }
                    Spacer()
                    Text("\(TranscriptStore.shared.records.count) записей")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("Записи лежат в ~/Library/Application Support/Whisperer, зашифрованы AES-GCM ключом из связки ключей. Наружу не отправляются.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("Как пользоваться") {
                VStack(alignment: .leading, spacing: 6) {
                    hint("Зажать правый ⌘", "говорите, отпустите — текст вставится")
                    hint("Короткое нажатие правого ⌘", "режим «без рук»: ещё одно нажатие завершает")
                    hint("Escape", "отменить запись «без рук»")
                    hint("Правый ⌘ + клавиша", "шорткат отменяет запись; Space при включённой защите игнорируется после порога удержания")
                }
                .font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 620)
        .onReceive(permissionTimer) { _ in
            hotkeyConfigurationMessage = DictationController.shared.hotkeyConfigurationMessage
            micAuthorized = AudioRecorder.microphoneAuthorization == .authorized
            axAuthorized = RightCommandMonitor.hasAccessibilityPermission
            inputMonitoringAuthorized = RightCommandMonitor.hasInputMonitoringPermission
            // Cheap enough at 1.5 s and only while this window is open — it keeps the list
            // honest when a headset is plugged in or a display is disconnected.
            inputDevices = AudioDevices.inputs()
            systemDefaultInput = AudioDevices.systemDefaultInputName()
        }
    }

    /// The stored UID no longer matches anything plugged in.
    private var selectedDeviceMissing: Bool {
        !inputDeviceUID.isEmpty && !inputDevices.contains { $0.id == inputDeviceUID }
    }

    private var inputDeviceCaption: String {
        if selectedDeviceMissing {
            return "Выбранный микрофон сейчас не подключён — запись пойдёт с системного входа."
        }
        if inputDeviceUID.isEmpty {
            let name = systemDefaultInput ?? "не определён"
            return "Сейчас это «\(name)». Системный вход не переключается сам, когда вы закрываете крышку ноутбука — если запись выходит пустой, проверьте его здесь."
        }
        return "Не зависит от системного входа: запись всегда идёт с выбранного микрофона."
    }

    private func hint(_ key: String, _ description: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .fontWeight(.medium)
                .frame(width: 190, alignment: .leading)
            Text(description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func permissionRow(
        title: String,
        caption: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(caption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(granted ? Color.green : Color.orange)
            }
            Spacer()
            if !granted {
                Button("Выдать", action: action)
            }
        }
    }

    private func pasteKeyFromClipboard() {
        guard let clipboard = NSPasteboard.general.string(forType: .string) else { return }
        apiKey = clipboard.trimmingCharacters(in: .whitespacesAndNewlines)
        saveKey()
    }

    private func saveKey() {
        Settings.shared.apiKey = apiKey
        savedKeyConfirmation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { savedKeyConfirmation = false }
    }
}
