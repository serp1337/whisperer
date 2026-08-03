import CryptoKit
import Foundation
import SwiftUI

/// Local, encrypted history of everything dictated.
///
/// The file lives in Application Support and is sealed with AES-GCM using a key held in
/// the keychain. That combination is what keeps this from undoing the privacy work
/// elsewhere in the app: the file is 0600, and even a process that manages to read it
/// gets ciphertext, because the key is bound by keychain ACL to this signed app.
@MainActor
final class TranscriptStore: ObservableObject {
    static let shared = TranscriptStore()

    /// Newest first — that is the order the UI wants and the order we trim from.
    @Published private(set) var records: [TranscriptRecord] = []
    @Published private(set) var loadFailure: String?

    private let directory: URL
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.serp1337.whisperer.history", qos: .utility)

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("Whisperer", isDirectory: true)
        fileURL = directory.appendingPathComponent("history.dat")
        load()
    }

    // MARK: - Mutations

    func add(_ record: TranscriptRecord) {
        guard Settings.shared.keepHistory else { return }
        records.insert(record, at: 0)
        trim()
        persist()
        Log.app.info("history: stored record, \(self.records.count, privacy: .public) total")
    }

    func delete(_ record: TranscriptRecord) {
        records.removeAll { $0.id == record.id }
        persist()
    }

    func delete(atOffsets offsets: IndexSet, in visible: [TranscriptRecord]) {
        let ids = Set(offsets.map { visible[$0].id })
        records.removeAll { ids.contains($0.id) }
        persist()
    }

    /// Wipes the history file and the key that decrypts it, so nothing recoverable is left.
    func deleteAll() {
        records = []
        loadFailure = nil
        try? FileManager.default.removeItem(at: fileURL)
        Keychain.deleteHistoryEncryptionKey()
        Log.app.info("history: cleared")
    }

    /// Applies a newly lowered retention limit right away.
    func applyRetentionLimit() {
        let before = records.count
        trim()
        if records.count != before { persist() }
    }

    func search(_ query: String) -> [TranscriptRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return records }
        return records.filter {
            $0.text.localizedCaseInsensitiveContains(trimmed)
                || ($0.application?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    private func trim() {
        let limit = Settings.shared.historyLimit
        guard limit > 0, records.count > limit else { return }
        records.removeLast(records.count - limit)
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        guard let keyData = Keychain.historyEncryptionKey() else {
            loadFailure = "Не удалось получить ключ шифрования из связки ключей."
            return
        }

        do {
            let sealed = try Data(contentsOf: fileURL)
            let box = try AES.GCM.SealedBox(combined: sealed)
            let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: keyData))
            records = try JSONDecoder.history.decode([TranscriptRecord].self, from: plaintext)
            Log.app.info("history: loaded \(self.records.count, privacy: .public) record(s)")
        } catch {
            // Most likely cause: the history key was deleted (e.g. by "clear history") while
            // the file survived. Say so instead of pretending the history is empty.
            loadFailure = "История не расшифровывается — вероятно, ключ был удалён. Старые записи недоступны."
            Log.app.error("history: decrypt failed — \(String(describing: error), privacy: .private)")
        }
    }

    private func persist() {
        guard Settings.shared.keepHistory else { return }
        let snapshot = records
        let directory = directory
        let fileURL = fileURL

        guard let keyData = Keychain.historyEncryptionKey() else {
            Log.app.error("history: no encryption key, not writing")
            return
        }

        queue.async {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )

                let plaintext = try JSONEncoder.history.encode(snapshot)
                let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: keyData))
                guard let combined = sealed.combined else { return }

                // Write via a temp file so a crash mid-write cannot truncate the history,
                // and set 0600 before any content lands on disk.
                let temp = directory.appendingPathComponent("history-\(UUID().uuidString).tmp")
                FileManager.default.createFile(
                    atPath: temp.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
                try combined.write(to: temp, options: .atomic)
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temp)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            } catch {
                Log.app.error("history: write failed — \(String(describing: error), privacy: .private)")
            }
        }
    }
}

private extension JSONEncoder {
    static let history: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension JSONDecoder {
    static let history: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
