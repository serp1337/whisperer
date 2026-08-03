import Foundation

enum WhisperError: LocalizedError {
    case missingAPIKey
    case fileTooLarge(bytes: Int)
    case api(status: Int, message: String)
    case emptyTranscript
    case network(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Не задан OpenAI API-ключ — откройте «Настройки…» в меню."
        case .fileTooLarge(let bytes):
            let mb = Double(bytes) / 1_048_576
            return String(format: "Запись слишком длинная (%.1f МБ, лимит 25 МБ).", mb)
        case .api(let status, let message):
            return "OpenAI вернул ошибку \(status): \(message)"
        case .emptyTranscript:
            return "Не удалось распознать речь — тишина?"
        case .network(let detail):
            return "Сеть недоступна: \(detail)"
        }
    }
}

/// Uploads a recording to OpenAI's audio transcription endpoint.
struct WhisperClient {
    private static let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    private static let maxUploadBytes = 25 * 1024 * 1024

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 180
        session = URLSession(configuration: config)
    }

    func transcribe(fileURL: URL) async throws -> String {
        let settings = Settings.shared
        guard let apiKey = settings.apiKey else { throw WhisperError.missingAPIKey }

        let audio = try Data(contentsOf: fileURL)
        guard audio.count <= Self.maxUploadBytes else {
            throw WhisperError.fileTooLarge(bytes: audio.count)
        }

        let boundary = "whisperer.\(UUID().uuidString)"
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n")
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            body.append("\(value)\r\n")
        }

        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\n")
        body.append("Content-Type: audio/wav\r\n\r\n")
        body.append(audio)
        body.append("\r\n")

        field("model", settings.model.rawValue)
        field("response_format", "json")
        if let language = settings.language { field("language", language) }
        let prompt = settings.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty { field("prompt", prompt) }

        body.append("--\(boundary)--\r\n")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, from: body)
        } catch {
            throw WhisperError.network(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw WhisperError.api(status: status, message: Self.errorMessage(from: data))
        }

        struct TranscriptionResponse: Decodable { let text: String }
        guard let decoded = try? JSONDecoder().decode(TranscriptionResponse.self, from: data) else {
            throw WhisperError.api(status: status, message: "неожиданный формат ответа")
        }

        let text = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw WhisperError.emptyTranscript }
        return text
    }

    private static func errorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            struct Payload: Decodable { let message: String }
            let error: Payload
        }
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            return envelope.error.message
        }
        return String(data: data, encoding: .utf8) ?? "неизвестная ошибка"
    }
}

private extension Data {
    mutating func append(_ string: String) {
        append(Data(string.utf8))
    }
}
