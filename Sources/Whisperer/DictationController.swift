import AppKit
import AVFoundation

enum DictationState: Equatable {
    case idle
    case recording(handsFree: Bool)
    case transcribing
    case error(String)
}

/// Wires the hotkey, the recorder, the API client and the text output together.
@MainActor
final class DictationController {
    static let shared = DictationController()

    private(set) var state: DictationState = .idle {
        didSet {
            if case .recording(let handsFree) = state {
                monitor.setRecordingState(active: true, handsFree: handsFree)
            } else {
                monitor.setRecordingState(active: false, handsFree: false)
            }
            if state != oldValue { onStateChange?(state) }
        }
    }

    /// Observed by the status item and the overlay.
    var onStateChange: ((DictationState) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onTranscript: ((String) -> Void)?

    private let recorder = AudioRecorder()
    private let client = WhisperClient()
    private lazy var monitor = RightCommandMonitor { [weak self] event in
        self?.handle(event)
    }
    private var errorResetWork: DispatchWorkItem?
    private var forgetTranscriptWork: DispatchWorkItem?

    /// Kept only so the menu can re-copy it. Dropped after `forgetTranscriptAfter` so a
    /// long-running background app is not sitting on the last thing the user dictated.
    private(set) var lastTranscript: String?

    /// Fired when the retained transcript is dropped, so the menu can disable its entry.
    var onTranscriptForgotten: (() -> Void)?

    private init() {
        recorder.onLevel = { [weak self] level in self?.onLevel?(level) }
    }

    // MARK: - Lifecycle

    @discardableResult
    func startMonitoring() -> Bool {
        monitor.start()
    }

    func stopMonitoring() {
        monitor.stop()
    }

    var isMonitoring: Bool { monitor.isRunning }
    var hotkeyConfigurationMessage: String? { monitor.configurationMessage }

    func refreshHotkeyConfiguration(forceReinstall: Bool = false) {
        monitor.refreshConfiguration(forceReinstall: forceReinstall)
    }

    // MARK: - Hotkey handling

    private func handle(_ event: HotkeyEvent) {
        switch event {
        case .pressed:
            switch state {
            case .recording:
                // Leading edge of the gesture that ends a hands-free session — wait for the release.
                break
            case .idle, .transcribing, .error:
                // Starting a new take while the previous one uploads is fine; the in-flight
                // result will still be delivered.
                beginRecording(handsFree: false)
            }

        case .releasedAfterHold:
            if case .recording = state { finishRecording() }

        case .tapped:
            switch state {
            case .recording(handsFree: false):
                // Too short to be push-to-talk: keep the mic open until the next tap.
                state = .recording(handsFree: true)
                Sound.play(.handsFree)
            case .recording(handsFree: true):
                finishRecording()
            default:
                break
            }

        case .aborted:
            if case .recording = state { cancelRecording() }
        }
    }

    // MARK: - Recording

    private func beginRecording(handsFree: Bool) {
        errorResetWork?.cancel()

        guard Settings.shared.apiKey != nil else {
            report(WhisperError.missingAPIKey)
            return
        }

        switch AudioRecorder.microphoneAuthorization {
        case .authorized:
            break
        case .notDetermined:
            AudioRecorder.requestMicrophonePermission { _ in }
            return
        default:
            report(AudioRecorderError.microphonePermissionDenied)
            return
        }

        do {
            try recorder.start()
            state = .recording(handsFree: handsFree)
            Sound.play(.start)
            Log.audio.info("recording started")
        } catch {
            report(error)
        }
    }

    private func cancelRecording() {
        monitor.setRecordingState(active: false, handsFree: false)
        recorder.cancel()
        state = .idle
        Sound.play(.cancel)
    }

    private func finishRecording() {
        monitor.setRecordingState(active: false, handsFree: false)

        guard let take = recorder.stop() else {
            state = .idle
            return
        }

        guard take.duration >= Settings.shared.minimumDuration else {
            Log.audio.info("take discarded: \(take.duration, format: .fixed(precision: 2))s is too short")
            try? FileManager.default.removeItem(at: take.url)
            state = .idle
            return
        }
        Log.audio.info("take finished: \(take.duration, format: .fixed(precision: 2))s")

        Sound.play(.stop)
        state = .transcribing

        // Capture the target app now: by the time the upload returns, our own settings
        // window or another app may well be frontmost, and the history would record it.
        let target = NSWorkspace.shared.frontmostApplication?.localizedName

        Task { [client] in
            defer { try? FileManager.default.removeItem(at: take.url) }
            do {
                var text = try await client.transcribe(fileURL: take.url)
                if Settings.shared.trimTrailingNewline {
                    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                await MainActor.run { self.deliver(text, duration: take.duration, application: target) }
            } catch {
                await MainActor.run { self.report(error) }
            }
        }
    }

    // MARK: - Output

    private func deliver(_ text: String, duration: TimeInterval, application: String?) {
        lastTranscript = text
        scheduleTranscriptExpiry()
        onTranscript?(text)

        TranscriptStore.shared.add(TranscriptRecord(
            text: text,
            duration: duration,
            model: Settings.shared.model.rawValue,
            language: Settings.shared.language,
            application: application
        ))
        let delivery = TextInjector.deliver(text)
        Log.app.info("transcript delivered: \(text.count, privacy: .public) chars, \(String(describing: delivery), privacy: .public)")

        // The user may already be dictating the next line — don't stomp on that state.
        guard case .transcribing = state else {
            Sound.play(.success)
            return
        }

        if case .copiedOnly(let reason) = delivery, let reason {
            state = .error(reason)
            Sound.play(.failure)
            scheduleErrorReset()
        } else {
            state = .idle
            Sound.play(.success)
        }
    }

    private func report(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        // The message can quote the server's response, and OpenAI echoes a partially
        // masked API key on auth failures ("Incorrect API key provided: sk-proj-abc***").
        // The category is safe to publish; the text is not.
        Log.app.error("\(Self.category(of: error), privacy: .public) — \(message, privacy: .private)")
        Sound.play(.failure)

        // A take that failed while the user is already dictating the next one gets the
        // sound but not the HUD — replacing "Recording" with an error would be a lie.
        if case .recording = state { return }
        state = .error(message)
        scheduleErrorReset()
    }

    /// A publishable label for an error — enough to debug from the log, no payload.
    private static func category(of error: Error) -> String {
        switch error {
        case let error as WhisperError:
            switch error {
            case .missingAPIKey: return "missing-api-key"
            case .fileTooLarge: return "file-too-large"
            case .api(let status, _): return "api-status-\(status)"
            case .emptyTranscript: return "empty-transcript"
            case .network: return "network"
            }
        case let error as AudioRecorderError:
            switch error {
            case .microphonePermissionDenied: return "microphone-denied"
            case .engineFailed: return "audio-engine-failed"
            case .noAudioCaptured: return "no-audio"
            }
        default:
            return "unknown"
        }
    }

    private func scheduleTranscriptExpiry() {
        forgetTranscriptWork?.cancel()
        let delay = Settings.shared.forgetTranscriptAfter
        guard delay > 0 else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lastTranscript = nil
            self.onTranscriptForgotten?()
            Log.app.info("retained transcript dropped")
        }
        forgetTranscriptWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleErrorReset() {
        errorResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, case .error = self.state else { return }
            self.state = .idle
        }
        errorResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }
}

/// Short system sounds that make the state change audible without stealing focus.
enum Sound {
    enum Kind {
        case start, stop, handsFree, cancel, success, failure
    }

    static func play(_ kind: Kind) {
        guard Settings.shared.playFeedbackSounds else { return }
        let name: String
        switch kind {
        case .start: name = "Tink"
        case .stop: name = "Pop"
        case .handsFree: name = "Morse"
        case .cancel: name = "Funk"
        case .success: name = "Bottle"
        case .failure: name = "Basso"
        }
        NSSound(named: name)?.play()
    }
}
