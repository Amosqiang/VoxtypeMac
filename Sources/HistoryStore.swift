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
}

final class HistoryStore {
    static let shared = HistoryStore()

    private let fileURL: URL
    private(set) var entries: [TranscriptEntry] = []
    var onChange: (() -> Void)?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Voxtype", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    func add(text: String,
             rawText: String,
             durationSec: Double,
             inferMs: Int,
             language: String,
             mode: String) {
        let entry = TranscriptEntry(
            id: UUID(),
            timestamp: Date(),
            text: text,
            rawText: rawText,
            durationSec: durationSec,
            inferMs: inferMs,
            language: language,
            mode: mode
        )
        entries.insert(entry, at: 0)
        save()
        onChange?()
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
        return entries.filter { $0.text.localizedCaseInsensitiveContains(q) }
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
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([TranscriptEntry].self, from: data) {
            entries = decoded
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
