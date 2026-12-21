import AppKit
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

    private static let seedVersionKey = "dictionarySeedVersion"
    private static let currentSeedVersion = 2

    static let defaultStarterRules: [(aliases: String, target: String)] = [
        ("克劳德,claud,clawed", "Claude"),
        ("安斯罗皮克,asropic,ansropic,anthro pic", "Anthropic"),
        ("索内特,sonet", "Sonnet"),
        ("奥普斯", "Opus"),
        ("恰特GPT,chat gpt", "ChatGPT"),
        ("open ai,奥本AI", "OpenAI"),
        ("杰米尼,jemini", "Gemini"),
        ("科瑟,curser", "Cursor"),
        ("安提格拉维蒂,反重力", "Antigravity"),
        ("沃克斯泰普,沃克泰普", "Voxtype"),
        ("太空马斯克,思贝斯马克斯", "Spacemux"),
        ("吉特哈布,给特哈布", "GitHub"),
        ("速派贝斯,supa base", "Supabase"),
        ("沃赛尔,vercell", "Vercel"),
        ("拉斯特,拉斯的,ru,ra", "Rust"),
        ("swift ui", "SwiftUI"),
        ("x code", "Xcode"),
        ("type script", "TypeScript"),
        ("派森,pyton", "Python"),
        ("M C P", "MCP")
    ]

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

    /// Builds a structured Qwen3-ASR context prompt (never a bare CSV list, to avoid prompt leaks).
    func buildHotwordContext() -> String? {
        var seen = Set<String>()
        var terms: [String] = []
        var totalChars = 0

        for rule in rules where rule.enabled {
            let trimmed = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { continue }

            let addedChars = terms.isEmpty ? trimmed.count : (2 + trimmed.count)
            if terms.count >= 60 || totalChars + addedChars > 500 {
                break
            }
            seen.insert(key)
            terms.append(trimmed)
            totalChars += addedChars
        }

        guard !terms.isEmpty else { return nil }
        return "Technical terms: " + terms.joined(separator: ", ")
    }

    /// Applies enabled dictionary rules, phonetic fuzzy matching for non-dictionary misspellings,
    /// and lightweight contextual disambiguation (e.g. "cloud" -> "Claude").
    func apply(to input: String) -> String {
        var text = input

        // 1. Exact/regex dictionary alias replacements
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

        // 2. Phonetic fuzzy snap for non-dictionary English typos (e.g. "asropic" -> "Anthropic")
        text = applyPhoneticFuzzyMatch(to: text)

        // 3. Contextual "cloud" -> "Claude" correction when Claude rule is enabled
        text = applyClaudeContextFix(to: text)

        return text
    }

    private func applyPhoneticFuzzyMatch(to input: String) -> String {
        let targets: [(target: String, lower: String, key: String)] = rules
            .filter { $0.enabled }
            .compactMap { rule in
                let t = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.count >= 5, Self.isPureASCIIAlpha(t) else { return nil }
                return (t, t.lowercased(), Self.phoneticKey(t))
            }
        guard !targets.isEmpty else { return input }

        let targetLowerSet = Set(targets.map(\.lower))
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])[A-Za-z]{5,}(?![A-Za-z0-9_])"#) else {
            return input
        }

        let nsText = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return input }

        let spellChecker = NSSpellChecker.shared
        let mutable = NSMutableString(string: input)

        for match in matches.reversed() {
            let word = nsText.substring(with: match.range)
            let lower = word.lowercased()
            if targetLowerSet.contains(lower) { continue }

            // Only touch words that are NOT valid English dictionary words
            let misspelled = spellChecker.checkSpelling(
                of: word,
                startingAt: 0,
                language: "en_US",
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            )
            guard misspelled.location != NSNotFound else { continue }

            let wordKey = Self.phoneticKey(word)
            var bestTarget: String?
            var bestScore: Double = 0

            for cand in targets {
                let pDist = Self.levenshtein(wordKey, cand.key)
                guard pDist <= 1 else { continue }
                let rawDist = Self.levenshtein(lower, cand.lower)
                let maxLen = max(lower.count, cand.lower.count)
                let sim = 1.0 - (Double(rawDist) / Double(max(1, maxLen)))
                if sim >= 0.68 && sim > bestScore {
                    bestScore = sim
                    bestTarget = cand.target
                }
            }

            if let replacement = bestTarget {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }

        return mutable as String
    }

    private func applyClaudeContextFix(to input: String) -> String {
        let claudeEnabled = rules.contains { $0.enabled && $0.target.caseInsensitiveCompare("Claude") == .orderedSame }
        guard claudeEnabled else { return input }
        guard let cloudRegex = try? NSRegularExpression(
            pattern: #"(?<![A-Za-z0-9_])cloud(?![A-Za-z0-9_])"#,
            options: [.caseInsensitive]
        ) else {
            return input
        }

        let nsText = input as NSString
        let matches = cloudRegex.matches(in: input, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return input }

        let aiContextKeywords = [
            "anthropic", "sonnet", "opus", "haiku", "code", "mcp",
            "agent", "cursor", "openai", "gemini", "chatgpt"
        ]
        let lowerText = input.lowercased()
        let hasSentenceAIContext = aiContextKeywords.contains { lowerText.contains($0) }

        let excludeAfter = ["computing", "flare", "native", "storage", "server", "drive", "icloud"]
        let zhBeforeChars = Set("用和让问叫给看写改找说帮把跟")
        let zhAfterKeywords = ["模型", "写", "代码", "版", "家", "的", "官", "账", "聊天", "对话"]

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let start = match.range.location
            let end = match.range.location + match.range.length

            let afterSubstring = nsText.substring(from: end)
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            if excludeAfter.contains(where: { afterSubstring.hasPrefix($0) }) {
                continue
            }

            let beforeTrimmed = nsText.substring(to: start).trimmingCharacters(in: .whitespaces)
            let isZhBefore = beforeTrimmed.last.map { zhBeforeChars.contains($0) } ?? false
            let isZhAfter = zhAfterKeywords.contains(where: { afterSubstring.hasPrefix($0) })

            if hasSentenceAIContext || isZhBefore || isZhAfter {
                mutable.replaceCharacters(in: match.range, with: "Claude")
            }
        }
        return mutable as String
    }

    static func phoneticKey(_ word: String) -> String {
        var s = word.lowercased()
        let replacements: [(String, String)] = [
            ("ph", "f"),
            ("th", "s"),
            ("ck", "k"),
            ("qu", "kw"),
            ("x", "ks")
        ]
        for (src, dst) in replacements {
            s = s.replacingOccurrences(of: src, with: dst)
        }
        if let ceRegex = try? NSRegularExpression(pattern: #"c([eiy])"#) {
            let range = NSRange(s.startIndex..., in: s)
            s = ceRegex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: "s$1")
        }
        s = s.replacingOccurrences(of: "c", with: "k")

        // Collapse consecutive duplicates
        var dedup: [Character] = []
        for ch in s {
            if dedup.last != ch {
                dedup.append(ch)
            }
        }
        guard let first = dedup.first else { return "" }
        let dropSet = Set("aeiouyhw")
        var key = String(first)
        for ch in dedup.dropFirst() where !dropSet.contains(ch) {
            key.append(ch)
        }
        return key
    }

    private static func isPureASCIIAlpha(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy {
            let v = $0.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
        }
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }

        var prev = Array(0...bChars.count)
        var curr = [Int](repeating: 0, count: bChars.count + 1)

        for i in 1...aChars.count {
            curr[0] = i
            for j in 1...bChars.count {
                let cost = (aChars[i - 1] == bChars[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        return prev[bChars.count]
    }

    private func load() {
        let defaults = UserDefaults.standard
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([DictionaryRule].self, from: data) {
            rules = decoded
            if defaults.integer(forKey: Self.seedVersionKey) < Self.currentSeedVersion {
                mergeMissingStarterRules()
                defaults.set(Self.currentSeedVersion, forKey: Self.seedVersionKey)
                save()
            }
            return
        }

        rules = Self.defaultStarterRules.map {
            DictionaryRule(id: UUID(), aliases: $0.aliases, target: $0.target, enabled: true)
        }
        defaults.set(Self.currentSeedVersion, forKey: Self.seedVersionKey)
        save()
    }

    private func mergeMissingStarterRules() {
        let existingTargets = Set(rules.map { $0.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        for starter in Self.defaultStarterRules.reversed() {
            if !existingTargets.contains(starter.target.lowercased()) {
                rules.insert(
                    DictionaryRule(id: UUID(), aliases: starter.aliases, target: starter.target, enabled: true),
                    at: 0
                )
            }
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(rules) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
