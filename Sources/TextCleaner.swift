import Foundation

struct TextCleaner {
    /// Cleans SenseVoice raw output: removes special tags, optional Mandarin spoken fillers,
    /// obvious stutters, normalizes punctuation, and applies personal dictionary replacements.
    static func clean(_ raw: String, removeFillers: Bool, applyDictionary: Bool = true) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }

        // 1. Strip any residual SenseVoice or Qwen3-ASR control tags
        text = replaceRegex(text, pattern: #"<\|[^|]+\|>"#, with: "")
        text = replaceRegex(text, pattern: #"^language\s+[A-Za-z]+<asr_text>\s*"#, with: "")
        text = replaceRegex(text, pattern: #"<asr_text>"#, with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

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

        // 6. Apply personal dictionary replacements (e.g. "ra" / "ru" / "拉斯特" -> "Rust")
        if applyDictionary && !text.isEmpty {
            text = DictionaryStore.shared.apply(to: text)
        }

        return text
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
