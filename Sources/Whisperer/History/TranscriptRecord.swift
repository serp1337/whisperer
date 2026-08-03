import Foundation

/// One completed dictation. `text` is the only sensitive field, but the whole record is
/// stored encrypted anyway — the metadata alone (when you dictated, into which app)
/// would be a fairly intimate log on its own.
struct TranscriptRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let text: String
    let createdAt: Date
    /// Length of the recording, not of the request.
    let duration: TimeInterval
    let model: String
    let language: String?
    /// Localised name of the app that was frontmost when the text was delivered.
    let application: String?

    init(
        id: UUID = UUID(),
        text: String,
        createdAt: Date = Date(),
        duration: TimeInterval,
        model: String,
        language: String?,
        application: String?
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.duration = duration
        self.model = model
        self.language = language
        self.application = application
    }

    var wordCount: Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }
}
