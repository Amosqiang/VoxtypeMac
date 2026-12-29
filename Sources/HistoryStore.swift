import Foundation

struct TranscriptEntry: Codable, Identifiable {
    let id: UUID
    let timestamp: Date
    let text: String
    let rawText: String
    let durationSec: Double
    let inferMs: Int
    let language: String
    let mode: String

    // Backward-compatible optional diagnostic & flywheel metadata (nil on legacy 479 entries)
    let peakDb: Float?
    let rmsDb: Float?
    let noiseFloorDb: Float?
    let agcGainDb: Float?
    let frontmostApp: String?
    let hotwordSnapshot: [String]?
    let modelVariant: String?
    let postCorrected: Bool?
    let llmText: String?
    var correctedText: String?

    init(id: UUID,
         timestamp: Date,
         text: String,
         rawText: String,
         durationSec: Double,
         inferMs: Int,
         language: String,
         mode: String,
         peakDb: Float? = nil,
         rmsDb: Float? = nil,
         noiseFloorDb: Float? = nil,
         agcGainDb: Float? = nil,
         frontmostApp: String? = nil,
         hotwordSnapshot: [String]? = nil,
         modelVariant: String? = nil,
         postCorrected: Bool? = nil,
         llmText: String? = nil,
         correctedText: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.text = text
        self.rawText = rawText
        self.durationSec = durationSec
        self.inferMs = inferMs
        self.language = language
        self.mode = mode
        self.peakDb = peakDb
        self.rmsDb = rmsDb
        self.noiseFloorDb = noiseFloorDb
        self.agcGainDb = agcGainDb
        self.frontmostApp = frontmostApp
        self.hotwordSnapshot = hotwordSnapshot
        self.modelVariant = modelVariant
        self.postCorrected = postCorrected
        self.llmText = llmText
        self.correctedText = correctedText
    }
}

final class HistoryStore {
    static let shared = HistoryStore()

    private let fileURL: URL?
    private(set) var entries: [TranscriptEntry] = []
    var onChange: (() -> Void)?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Voxtype", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    /// Isolated initializer for unit tests.
    init(fileURL: URL) {
        self.fileURL = fileURL
        load()
    }

    @discardableResult
    func add(id: UUID = UUID(),
             text: String,
             rawText: String,
             durationSec: Double,
             inferMs: Int,
             language: String,
             mode: String,
             peakDb: Float? = nil,
             rmsDb: Float? = nil,
             noiseFloorDb: Float? = nil,
             agcGainDb: Float? = nil,
             frontmostApp: String? = nil,
             hotwordSnapshot: [String]? = nil,
             modelVariant: String? = nil,
             postCorrected: Bool? = nil,
             llmText: String? = nil,
             correctedText: String? = nil) -> TranscriptEntry {
        let entry = TranscriptEntry(
            id: id,
            timestamp: Date(),
            text: text,
            rawText: rawText,
            durationSec: durationSec,
            inferMs: inferMs,
            language: language,
            mode: mode,
            peakDb: peakDb,
            rmsDb: rmsDb,
            noiseFloorDb: noiseFloorDb,
            agcGainDb: agcGainDb,
            frontmostApp: frontmostApp,
            hotwordSnapshot: hotwordSnapshot,
            modelVariant: modelVariant,
            postCorrected: postCorrected,
            llmText: llmText,
            correctedText: correctedText
        )
        entries.insert(entry, at: 0)
        save()
        onChange?()
        return entry
    }

    /// Records a user-verified correction without mutating the original `text` or `rawText`.
    @discardableResult
    func updateCorrection(id: UUID, correctedText: String) -> TranscriptEntry? {
        let trimmed = correctedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return nil }
        entries[idx].correctedText = trimmed.isEmpty ? nil : trimmed
        let updated = entries[idx]
        save()
        onChange?()
        return updated
    }

    func delete(id: UUID) {
        entries.removeAll { $0.id == id }
        save()
        onChange?()
    }

    func clearAll() {
        entries.removeAll()
        save()
        onChange?()
    }

    func filtered(by query: String) -> [TranscriptEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return entries }
        return entries.filter {
            $0.text.localizedCaseInsensitiveContains(q)
                || ($0.correctedText?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    func exportMarkdown(items: [TranscriptEntry]) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines: [String] = ["# Voxtype 语音识别历史记录", "", "导出时间：\(df.string(from: Date())) · 共 \(items.count) 条", ""]
        for item in items {
            let timeStr = df.string(from: item.timestamp)
            let dur = String(format: "%.1fs", item.durationSec)
            lines.append("### \(timeStr) (\(dur) · \(item.inferMs)ms)")
            lines.append("")
            lines.append(item.text)
            if let corr = item.correctedText, !corr.isEmpty {
                lines.append("")
                lines.append("> 修正参考：\(corr)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    func exportPlainText(items: [TranscriptEntry]) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return items.map { item in
            "[\(df.string(from: item.timestamp))] \(item.text)"
        }.joined(separator: "\n\n")
    }

    func exportJSON(items: [TranscriptEntry]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(items)
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([TranscriptEntry].self, from: data) {
            entries = decoded
        }
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
