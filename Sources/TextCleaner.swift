import Foundation

struct TextCleaner {
    private static let canonicalAcronyms: [String: String] = [
        "APP": "App",
        "IOS": "iOS",
        "ORCA": "Orca",
        "RUFUS": "Rufus",
        "RUFUOS": "Rufus"
    ]

    /// Cleans Qwen3-ASR / SenseVoice raw output: removes special tags, prompt leaks,
    /// optional Mandarin spoken fillers, obvious stutters, normalizes punctuation,
    /// merges space-split acronyms, and applies personal dictionary replacements.
    static func clean(_ raw: String,
                      removeFillers: Bool,
                      applyDictionary: Bool = true,
                      hotwordContext: String? = nil,
                      dictionaryTargets: [String]? = nil) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }

        // 1. Strip any residual SenseVoice or Qwen3-ASR control tags
        text = replaceRegex(text, pattern: #"<\|[^|]+\|>"#, with: "")
        text = replaceRegex(text, pattern: #"^language\s+[A-Za-z]+<asr_text>\s*"#, with: "")
        text = replaceRegex(text, pattern: #"<asr_text>"#, with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1b. Drop full Qwen3-ASR system-prompt leaks or strip embedded/trailing leaks
        if isHotwordPromptLeak(text, hotwordContext: hotwordContext, dictionaryTargets: dictionaryTargets) {
            VoxtypeLogger.shared.log("Dropped Qwen3-ASR hotword prompt leak: \(text.prefix(120))")
            return ""
        }
        let stripped = stripEmbeddedHotwordPrompt(
            text,
            hotwordContext: hotwordContext,
            dictionaryTargets: dictionaryTargets
        )
        if stripped != text {
            VoxtypeLogger.shared.log("Stripped embedded Qwen3-ASR hotword prompt leak (len \(text.count) -> \(stripped.count))")
            text = stripped
        }
        if text.isEmpty { return "" }

        if removeFillers {
            // 2. Collapse obvious stutters first so repeated fillers like "那个那个" collapse cleanly
            text = replaceRegex(text, pattern: #"([\u{4e00}-\u{9fff}])\1{2,}"#, with: "$1")
            text = replaceRegex(text, pattern: #"([我就那这的了在是有不也还要把被给和与跟])\1+"#, with: "$1")
            text = replaceRegex(text, pattern: #"(就是|那个|然后|所以|因为|但是|其实|比如)\1+"#, with: "$1")

            // 3. Iteratively remove leading spoken fillers
            let leadingWithPunct = #"^(?:呃+|嗯+|啊+|哦+|噢+|诶+|哎+|那个+|就是说|就是|然后呢|然后|其实吧|怎么说呢|那啥)[，,、\s]+"#
            let leadingBeforePronoun = #"^(?:呃+|嗯+|啊+|那个|就是说|就是)(?=(?:我|你|他|她|它|咱|这|那|今天|明天|刚才|现在))"#
            for _ in 0..<5 {
                var next = replaceRegex(text, pattern: leadingWithPunct, with: "")
                next = replaceRegex(next, pattern: leadingBeforePronoun, with: "")
                if next == text { break }
                text = next
            }
            text = replaceRegex(text, pattern: #"^(?:呃+|嗯+|啊+)(?=[\u{4e00}-\u{9fff}])"#, with: "")

            // 4. Remove mid-sentence pause fillers surrounded by punctuation/spaces
            // (Keep "那个" untouched here to avoid accidentally stripping demonstrative pronouns.)
            let midIsolatedPattern = #"([，,、。！？\s])(?:呃+|嗯+|啊+|哦+|噢+|诶+|就是说|然后呢)[，,、\s]+"#
            for _ in 0..<3 {
                let next = replaceRegex(text, pattern: midIsolatedPattern, with: "$1")
                if next == text { break }
                text = next
            }
            text = replaceRegex(text, pattern: #"(?<=[\u{4e00}-\u{9fff}])(?:呃+|嗯+)(?=[\u{4e00}-\u{9fff}])"#, with: "")
            text = replaceRegex(text, pattern: #"[，,、\s]+(?:呃+|嗯+|啊+)(?=[。！？.!?]|$)"#, with: "")
        }

        // 5. Normalize punctuation
        text = normalizePunctuation(text)

        // 5b. Deterministically merge space-split uppercase acronyms (e.g. "L E D" -> "LED", "A P P" -> "App")
        // while never touching "U 盘", "A 股", or normal English words like "I am a developer".
        if !text.isEmpty {
            text = mergeSpacedAcronyms(text)
        }

        // 6. Apply personal dictionary replacements
        if applyDictionary && !text.isEmpty {
            text = DictionaryStore.shared.apply(to: text)
        }

        return text
    }

    /// Filters a single ASR chunk before segments are joined: returns empty string if the whole chunk
    /// is a hotword prompt leak, or strips an embedded/trailing hotword list while preserving speech prose.
    static func sanitizeChunk(_ rawChunk: String,
                              hotwordContext: String? = nil,
                              dictionaryTargets: [String]? = nil) -> String {
        var text = rawChunk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        text = replaceRegex(text, pattern: #"<\|[^|]+\|>"#, with: "")
        text = replaceRegex(text, pattern: #"^language\s+[A-Za-z]+<asr_text>\s*"#, with: "")
        text = replaceRegex(text, pattern: #"<asr_text>"#, with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if isHotwordPromptLeak(text, hotwordContext: hotwordContext, dictionaryTargets: dictionaryTargets) {
            return ""
        }

        return stripEmbeddedHotwordPrompt(
            text,
            hotwordContext: hotwordContext,
            dictionaryTargets: dictionaryTargets
        )
    }

    /// Safely strips mid-sentence or trailing embedded hotword prompt leaks such as
    /// `"刚才说到这个。Technical terms: Claude, Anthropic, ..."` without harming normal prose containing "technical".
    static func stripEmbeddedHotwordPrompt(_ text: String,
                                           hotwordContext: String? = nil,
                                           dictionaryTargets: [String]? = nil) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let pattern = #"(?i)(?:technical terms|vocabulary|hotwords)\s*[:：]\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return trimmed
        }

        let nsText = trimmed as NSString
        let matches = regex.matches(in: trimmed, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return trimmed }

        let resolvedContext = hotwordContext ?? DictionaryStore.shared.buildHotwordContext()
        let contextBodyLower = resolvedContext
            .map { stripLabelPrefix($0).lowercased() } ?? ""
        let enabledTargets = resolveEnabledTargets(dictionaryTargets)

        for match in matches {
            let markerStart = match.range.location
            let bodyStart = match.range.location + match.range.length
            let body = nsText.substring(from: bodyStart).trimmingCharacters(in: .whitespacesAndNewlines)

            // Require a non-word boundary before the marker so e.g. "mytechnical terms:" isn't hit
            if markerStart > 0 {
                let prevCharRange = NSRange(location: markerStart - 1, length: 1)
                let prev = nsText.substring(with: prevCharRange)
                if prev.unicodeScalars.allSatisfy({
                    let v = $0.value
                    return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95
                }) {
                    continue
                }
            }

            let looksLikeLeak = isLeakBody(
                body,
                contextBodyLower: contextBodyLower,
                enabledTargets: enabledTargets
            )
            guard looksLikeLeak else { continue }

            var prefix = nsText.substring(to: markerStart)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Clean a dangling comma/semicolon left immediately before the stripped leak marker
            prefix = replaceRegex(prefix, pattern: #"[，,、；;：\s]+$"#, with: "")
            return prefix
        }

        return trimmed
    }

    /// Detects when Qwen3-ASR echoes its system hotword context verbatim or dumps a comma-separated list of dictionary terms.
    static func isHotwordPromptLeak(_ text: String,
                                    hotwordContext: String? = nil,
                                    dictionaryTargets: [String]? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let lower = trimmed.lowercased()
        let leakPrefixes = ["technical terms:", "technical terms：", "vocabulary:", "vocabulary：", "hotwords:", "hotwords："]
        if leakPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }

        let resolvedContext = hotwordContext ?? DictionaryStore.shared.buildHotwordContext()
        if let context = resolvedContext {
            let ctxLower = context.lowercased()
            let ctxBody = stripLabelPrefix(context).lowercased()
            if !ctxBody.isEmpty && (lower == ctxLower || lower == ctxBody) {
                return true
            }
        }

        // Heuristic: comma-separated list with no Chinese prose made mostly of enabled dictionary targets
        let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        guard !hasCJK && trimmed.contains(",") else { return false }

        let enabledTargets = resolveEnabledTargets(dictionaryTargets)
        guard !enabledTargets.isEmpty else { return false }

        let parts = trimmed
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard parts.count >= 4 else { return false }

        let matchCount = parts.filter { enabledTargets.contains($0) }.count
        return Double(matchCount) / Double(parts.count) >= 0.65
    }

    /// Merges sequences of >=2 single uppercase ASCII letters separated by single spaces
    /// (e.g. "L E D" -> "LED", "A P P" -> "App", "R U F U O S" -> "Rufus").
    /// Leaves single-letter + CJK ("U 盘", "A 股") and normal English sentences ("I am a developer") untouched.
    static func mergeSpacedAcronyms(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![A-Za-z0-9_])([A-Z])(?: ([A-Z]))+(?![A-Za-z0-9_])"#,
            options: []
        ) else {
            return input
        }

        let nsText = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return input }

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let raw = nsText.substring(with: match.range)
            let merged = raw.replacingOccurrences(of: " ", with: "")
            let replacement = canonicalAcronyms[merged] ?? merged
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    private static func isLeakBody(_ body: String,
                                   contextBodyLower: String,
                                   enabledTargets: Set<String>) -> Bool {
        let lowerBody = body.lowercased()
        if lowerBody.isEmpty { return false }

        // Direct prefix match against the current hotword prompt body
        if !contextBodyLower.isEmpty {
            let probeLen = min(20, contextBodyLower.count)
            let probe = String(contextBodyLower.prefix(probeLen))
            if lowerBody == contextBodyLower || lowerBody.hasPrefix(probe) {
                return true
            }
        }

        let parts = body
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return false }

        if !enabledTargets.isEmpty {
            let hitCount = parts.filter { part in
                let stripped = part.trimmingCharacters(in: CharacterSet(charactersIn: ".。!！;；"))
                return enabledTargets.contains(stripped)
            }.count
            if hitCount >= 2 || (parts.count >= 3 && Double(hitCount) / Double(parts.count) >= 0.5) {
                return true
            }
        }

        return false
    }

    private static func stripLabelPrefix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for prefix in ["technical terms:", "technical terms：", "vocabulary:", "vocabulary：", "hotwords:", "hotwords："] {
            if lower.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    private static func resolveEnabledTargets(_ override: [String]?) -> Set<String> {
        let source: [String]
        if let override {
            source = override
        } else {
            source = DictionaryStore.shared.rules
                .filter { $0.enabled }
                .map { $0.target }
        }
        return Set(
            source
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
    }

    private static func normalizePunctuation(_ input: String) -> String {
        var text = input
        text = replaceRegex(text, pattern: #"[，,、]{2,}"#, with: "，")
        text = replaceRegex(text, pattern: #"[，,、]([。！？.!?])"#, with: "$1")
        text = replaceRegex(text, pattern: #"^[，,、。；;：\s]+"#, with: "")
        text = replaceRegex(text, pattern: #"(?<=[\u{4e00}-\u{9fff}])\s+(?=[\u{4e00}-\u{9fff}])"#, with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceRegex(_ text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}
