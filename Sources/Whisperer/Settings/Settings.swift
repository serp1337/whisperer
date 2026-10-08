import Foundation

enum TranscriptionModel: String, CaseIterable, Identifiable {
    case whisper1 = "whisper-1"
    case gpt4oMiniTranscribe = "gpt-4o-mini-transcribe"
    case gpt4oTranscribe = "gpt-4o-transcribe"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whisper1: return "whisper-1 (классический Whisper)"
        case .gpt4oMiniTranscribe: return "gpt-4o-mini-transcribe (быстрее, точнее)"
        case .gpt4oTranscribe: return "gpt-4o-transcribe (максимальное качество)"
        }
    }

    /// `whisper-1` is the only model that accepts `verbose_json` / timestamp options.
    var supportsVerboseJSON: Bool { self == .whisper1 }
}

enum OutputMode: String, CaseIterable, Identifiable {
    case pasteIntoFocusedApp
    case clipboardOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pasteIntoFocusedApp: return "Вставлять в активное окно"
        case .clipboardOnly: return "Только копировать в буфер"
        }
    }
}

/// App preferences. Everything except the API key lives in `UserDefaults`;
/// the key itself goes to the keychain.
final class Settings {
    static let shared = Settings()

    private let defaults: UserDefaults

    private enum Key {
        static let model = "model"
        static let inputDeviceUID = "inputDeviceUID"
        static let language = "language"
        static let prompt = "prompt"
        static let outputMode = "outputMode"
        static let playFeedbackSounds = "playFeedbackSounds"
        static let restoreClipboard = "restoreClipboard"
        static let holdThreshold = "holdThreshold"
        static let protectRecordingFromSpace = "protectRecordingFromSpace"
        static let minimumDuration = "minimumDuration"
        static let trimTrailingNewline = "trimTrailingNewline"
        static let concealFromClipboardHistory = "concealFromClipboardHistory"
        static let forgetTranscriptAfter = "forgetTranscriptAfter"
        static let keepHistory = "keepHistory"
        static let historyLimit = "historyLimit"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.model: TranscriptionModel.whisper1.rawValue,
            Key.inputDeviceUID: "",      // empty = follow the system default input
            Key.language: "",            // empty = auto-detect
            Key.prompt: "",
            Key.outputMode: OutputMode.pasteIntoFocusedApp.rawValue,
            Key.playFeedbackSounds: true,
            Key.restoreClipboard: true,
            Key.holdThreshold: 0.35,
            Key.protectRecordingFromSpace: false,
            Key.minimumDuration: 0.4,
            Key.trimTrailingNewline: true,
            Key.concealFromClipboardHistory: true,
            Key.forgetTranscriptAfter: 600.0,
            Key.keepHistory: true,
            Key.historyLimit: 500,
        ])
    }

    var apiKey: String? {
        get { Keychain.readAPIKey() }
        set { Keychain.writeAPIKey(newValue ?? "") }
    }

    var model: TranscriptionModel {
        get { TranscriptionModel(rawValue: defaults.string(forKey: Key.model) ?? "") ?? .whisper1 }
        set { defaults.set(newValue.rawValue, forKey: Key.model) }
    }

    /// CoreAudio UID of the microphone to record from, or `nil` to follow whatever the
    /// system default input is. A UID rather than an `AudioDeviceID` because device IDs
    /// are reassigned across reboots and replugs.
    var inputDeviceUID: String? {
        get {
            let value = (defaults.string(forKey: Key.inputDeviceUID) ?? "").trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        set { defaults.set(newValue ?? "", forKey: Key.inputDeviceUID) }
    }

    /// ISO-639-1 code passed to the API, or `nil` to let the model auto-detect.
    var language: String? {
        get {
            let value = (defaults.string(forKey: Key.language) ?? "").trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        set { defaults.set(newValue ?? "", forKey: Key.language) }
    }

    /// Optional vocabulary hint — names, jargon, spellings the model tends to get wrong.
    var prompt: String {
        get { defaults.string(forKey: Key.prompt) ?? "" }
        set { defaults.set(newValue, forKey: Key.prompt) }
    }

    var outputMode: OutputMode {
        get { OutputMode(rawValue: defaults.string(forKey: Key.outputMode) ?? "") ?? .pasteIntoFocusedApp }
        set { defaults.set(newValue.rawValue, forKey: Key.outputMode) }
    }

    var playFeedbackSounds: Bool {
        get { defaults.bool(forKey: Key.playFeedbackSounds) }
        set { defaults.set(newValue, forKey: Key.playFeedbackSounds) }
    }

    var restoreClipboard: Bool {
        get { defaults.bool(forKey: Key.restoreClipboard) }
        set { defaults.set(newValue, forKey: Key.restoreClipboard) }
    }

    /// Press shorter than this flips the session into hands-free (toggle) mode.
    var holdThreshold: TimeInterval {
        get { defaults.double(forKey: Key.holdThreshold) }
        set { defaults.set(newValue, forKey: Key.holdThreshold) }
    }

    /// Suppress Space during an established push-to-talk recording.
    var protectRecordingFromSpace: Bool {
        get { defaults.bool(forKey: Key.protectRecordingFromSpace) }
        set { defaults.set(newValue, forKey: Key.protectRecordingFromSpace) }
    }

    /// Recordings shorter than this are discarded instead of being uploaded.
    var minimumDuration: TimeInterval {
        get { defaults.double(forKey: Key.minimumDuration) }
        set { defaults.set(newValue, forKey: Key.minimumDuration) }
    }

    var trimTrailingNewline: Bool {
        get { defaults.bool(forKey: Key.trimTrailingNewline) }
        set { defaults.set(newValue, forKey: Key.trimTrailingNewline) }
    }

    /// Marks transcripts so clipboard managers keep them out of their on-disk history.
    var concealFromClipboardHistory: Bool {
        get { defaults.bool(forKey: Key.concealFromClipboardHistory) }
        set { defaults.set(newValue, forKey: Key.concealFromClipboardHistory) }
    }

    /// How long the last transcript stays in memory for "copy again". 0 = keep until quit.
    var forgetTranscriptAfter: TimeInterval {
        get { defaults.double(forKey: Key.forgetTranscriptAfter) }
        set { defaults.set(newValue, forKey: Key.forgetTranscriptAfter) }
    }

    /// Whether finished dictations are written to the encrypted local history.
    var keepHistory: Bool {
        get { defaults.bool(forKey: Key.keepHistory) }
        set { defaults.set(newValue, forKey: Key.keepHistory) }
    }

    /// Maximum records kept; oldest are dropped first. 0 = unlimited.
    var historyLimit: Int {
        get { defaults.integer(forKey: Key.historyLimit) }
        set { defaults.set(newValue, forKey: Key.historyLimit) }
    }
}
