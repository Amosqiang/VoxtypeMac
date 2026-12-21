import Foundation

struct DictionaryRule: Codable, Identifiable, Equatable {
    let id: UUID
    /// Comma-separated misrecognized variants, e.g. "拉斯特,ru,ra"
    var aliases: String
    /// Canonical replacement target, e.g. "Rust"
    var target: String
    var enabled: Bool
}

final class DictionaryStore {
    static let shared = DictionaryStore()

    private let fileURL: URL
    private(set) var rules: [DictionaryRule] = []
    var onChange: (() -> Void)?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Voxtype", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("dictionary.json")
        load()
    }

    func add(aliases: String, target: String) {
        let a = aliases.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !t.isEmpty else { return }
        let rule = DictionaryRule(id: UUID(), aliases: a, target: t, enabled: true)
        rules.insert(rule, at: 0)
        save()
        onChange?()
    }

    func toggle(id: UUID) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].enabled.toggle()
        save()
        onChange?()
    }

    func delete(id: UUID) {
        rules.removeAll { $0.id == id }
        save()
        onChange?()
    }

    /// Applies enabled dictionary rules to recognized text.
    /// Uses word boundaries for pure ASCII aliases so e.g. "ru" won't break English words like "run",
    /// and direct case-insensitive matching for Chinese/mixed aliases.
    func apply(to input: String) -> String {
        var text = input
        for rule in rules where rule.enabled {
            let parts = rule.aliases
                .replacingOccurrences(of: "，", with: ",")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .sorted { $0.count > $1.count }

            for alias in parts {
                let escaped = NSRegularExpression.escapedPattern(for: alias)
                let isPureASCII = alias.unicodeScalars.allSatisfy { $0.isASCII }
                let pattern = isPureASCII
                    ? "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
                    : escaped
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let range = NSRange(text.startIndex..., in: text)
                    let safeTarget = NSRegularExpression.escapedTemplate(for: rule.target)
                    text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: safeTarget)
                }
            }
        }
        return text
    }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([DictionaryRule].self, from: data) {
            rules = decoded
            return
        }
        // Helpful starter rules (user can edit/delete/add anytime in Settings)
        rules = [
            DictionaryRule(id: UUID(), aliases: "拉斯特,拉斯的,ru,ra", target: "Rust", enabled: true),
            DictionaryRule(id: UUID(), aliases: "太空马斯克,思贝斯马克斯", target: "Spacemux", enabled: true),
            DictionaryRule(id: UUID(), aliases: "安提格拉维蒂,反重力", target: "Antigravity", enabled: true),
            DictionaryRule(id: UUID(), aliases: "沃克斯泰普,沃克泰普", target: "Voxtype", enabled: true),
            DictionaryRule(id: UUID(), aliases: "吉特哈布,给特哈布", target: "GitHub", enabled: true)
        ]
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(rules) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
