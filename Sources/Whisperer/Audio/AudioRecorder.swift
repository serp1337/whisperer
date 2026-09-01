import AVFoundation
import Foundation

enum AudioRecorderError: LocalizedError {
    case microphonePermissionDenied
    case engineFailed(String)
    case noAudioCaptured

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Нет доступа к микрофону. Системные настройки → Конфиденциальность → Микрофон."
        case .engineFailed(let detail):
            return "Не удалось запустить запись: \(detail)"
        case .noAudioCaptured:
            return "Аудио не записалось."
        }
    }
}

/// Captures microphone audio straight into a 16 kHz mono WAV file — the format Whisper
/// wants, which keeps uploads small (~32 KB/s) without a re-encode step.
final class AudioRecorder {
    /// Called on the main queue with a 0...1 loudness value, for the level meter.
    var onLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var outputURL: URL?
    private var startedAt: CFAbsoluteTime = 0
    private(set) var isRecording = false

    private static let targetSampleRate: Double = 16_000

    // MARK: - Housekeeping

    /// Deletes recordings orphaned by a crash or a force-quit between `stop()` and upload.
    /// Without this, a WAV of the user's voice can sit in /var/folders indefinitely.
    static func purgeOrphanedRecordings() {
        let temp = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: temp,
            includingPropertiesForKeys: nil
        ) else { return }

        var removed = 0
        for url in entries where url.lastPathComponent.hasPrefix("whisperer-") && url.pathExtension == "wav" {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        if removed > 0 {
            Log.audio.info("purged \(removed, privacy: .public) orphaned recording(s)")
        }
    }

    // MARK: - Permission

    static var microphoneAuthorization: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophonePermission(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    // MARK: - Recording

    func start() throws {
        guard !isRecording else { return }
        guard Self.microphoneAuthorization == .authorized else {
            throw AudioRecorderError.microphonePermissionDenied
        }

        let input = engine.inputNode
        applyPreferredInputDevice(to: input)

        // Read the format only after the device is chosen — it belongs to the device, and
        // reading it first would cache the format of whichever microphone was there before.
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            throw AudioRecorderError.engineFailed("микрофон недоступен")
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisperer-\(UUID().uuidString).wav")

        // Create the file up front with 0600. AVAudioFile would otherwise create it 0644,
        // leaving a recording of the user's voice readable by every other process running
        // as this user for as long as the upload takes.
        FileManager.default.createFile(
            atPath: url.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        )

        let fileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forWriting: url, settings: fileSettings)
        } catch {
            throw AudioRecorderError.engineFailed(error.localizedDescription)
        }

        // `processingFormat` is what `write(from:)` expects — deinterleaved float at the
        // file's sample rate — so the converter targets that, not the on-disk int16 format.
        guard let converter = AVAudioConverter(from: inputFormat, to: audioFile.processingFormat) else {
            throw AudioRecorderError.engineFailed("несовместимый формат микрофона")
        }

        self.file = audioFile
        self.converter = converter
        self.outputURL = url

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            cleanupAfterFailure()
            throw AudioRecorderError.engineFailed(error.localizedDescription)
        }

        startedAt = CFAbsoluteTimeGetCurrent()
        isRecording = true
    }

    /// Points the engine at the microphone chosen in settings.
    ///
    /// A missing device is not fatal: the user unplugged the headset, and recording from
    /// the system default beats refusing to record at all. It is logged rather than
    /// swallowed, because "why is it recording from the wrong mic" is otherwise invisible.
    private func applyPreferredInputDevice(to input: AVAudioInputNode) {
        guard let uid = Settings.shared.inputDeviceUID else { return }
        do {
            try AudioDevices.setInput(uid: uid, on: input.audioUnit)
        } catch {
            Log.audio.error("input device \(uid, privacy: .public) unavailable — \(error.localizedDescription, privacy: .public); falling back to system default")
        }
    }

    /// Stops the engine and returns the finished WAV plus its duration.
    @discardableResult
    func stop() -> (url: URL, duration: TimeInterval)? {
        guard isRecording else { return nil }
        isRecording = false

        engine.inputNode.removeTap(onBus: 0)
        engine.stop()

        let duration = CFAbsoluteTimeGetCurrent() - startedAt
        let url = outputURL
        // Closing the AVAudioFile flushes the WAV header with the final frame count.
        file = nil
        converter = nil
        outputURL = nil
        DispatchQueue.main.async { [weak self] in self?.onLevel?(0) }

        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, duration)
    }

    /// Stops and deletes the take.
    func cancel() {
        guard let result = stop() else { return }
        try? FileManager.default.removeItem(at: result.url)
    }

    private func cleanupAfterFailure() {
        if let url = outputURL { try? FileManager.default.removeItem(at: url) }
        file = nil
        converter = nil
        outputURL = nil
    }

    // MARK: - Tap

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let file, let converter else { return }

        let ratio = file.processingFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, output.frameLength > 0 else { return }
        try? file.write(from: output)

        publishLevel(from: buffer)
    }

    private func publishLevel(from buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }

        var sum: Float = 0
        for i in stride(from: 0, to: frames, by: 8) {
            let sample = channel[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float((frames + 7) / 8))
        // Map roughly -50 dBFS...0 dBFS onto 0...1 so quiet speech still moves the meter.
        let db = 20 * log10(max(rms, 1e-7))
        let level = max(0, min(1, (db + 50) / 50))

        DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
    }
}
