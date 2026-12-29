import AppKit
import Foundation

struct DictionaryRule: Codable, Identifiable, Equatable {
    let id: UUID
    /// Comma-separated misrecognized variants, e.g. "拉斯特,拉斯的"
    var aliases: String
    /// Canonical replacement target, e.g. "Rust"
    var target: String
    var enabled: Bool
}

struct HotwordContextSnapshot: Equatable {
    let prompt: String
    let terms: [String]
}

final class DictionaryStore {
    static let shared = DictionaryStore()

    private let fileURL: URL?
    private let userDefaults: UserDefaults?
    private(set) var rules: [DictionaryRule] = []
    var onChange: (() -> Void)?

    private static let seedVersionKey = "dictionarySeedVersion"
    private static let currentSeedVersion = 3

    /// Short pure-ASCII targets (length == 4) explicitly allowed in phonetic fuzzy matching.
    static let shortPhoneticWhitelist: Set<String> = ["orca", "neon", "opus"]

    /// Active workspace/project terms prioritized when the user is speaking in dev/agent apps.
    static let devWorkspacePriorityTerms: [String] = [
        "Orca", "Readest", "Verso", "VoxtypeMac", "Kindle",
        "button-mapper", "Dropbear", "LED", "DeepSeek", "Codex",
        "KOReader", "Gemini Neon", "Linear", "Ollama", "Rufus"
    ]

    static let devAppKeywords: [String] = [
        "orca", "antigravity", "terminal", "iterm", "cursor",
        "xcode", "ghostty", "warp", "visual studio code", "code", "zed"
    ]

    /// Starter rules ordered so more specific compounds (e.g. VoxtypeMac) precede shorter names (Voxtype).
    static let defaultStarterRules: [(aliases: String, target: String)] = [
        // Owner high-frequency project & domain terms (479-entry audit)
        ("奥瑞卡,奥瑞克,奥瑞,奥卡,orec,alrica,auric,O R C A", "Orca"),
        ("瑞迪斯特,瑞斯特", "Readest"),
        ("Vox Type Mac,Voxtype Mac,沃克斯泰普Mac", "VoxtypeMac"),
        ("欧拉玛", "Ollama"),
        ("R U F U S,R U F U O S", "Rufus"),
        ("drop bear", "Dropbear"),
        ("button mapper", "button-mapper"),
        ("gemini neon", "Gemini Neon"),
        ("", "Linear"),
        ("", "DeepSeek"),
        ("", "Verso"),
        ("", "Kindle"),
        ("", "Codex"),
        ("", "KOReader"),
        ("", "Redis"),
        // Core AI & dev terms
        ("克劳德,claud,clawed", "Claude"),
        ("安斯罗皮克,asropic,asuropic,ansropic,anthro pic", "Anthropic"),
        ("索内特,sonet", "Sonnet"),
        ("奥普斯", "Opus"),
        ("恰特GPT,chat gpt", "ChatGPT"),
        ("open AI,奥本AI", "OpenAI"),
        ("杰米尼,jemini", "Gemini"),
        ("科瑟,curser", "Cursor"),
        ("安提格拉维蒂,反重力,anti gravity", "Antigravity"),
        ("沃克斯泰普,沃克泰普", "Voxtype"),
        ("太空马斯克,思贝斯马克斯", "Spacemux"),
        ("吉特哈布,给特哈布", "GitHub"),
        ("速派贝斯,supa base", "Supabase"),
        ("沃赛尔,vercell", "Vercel"),
        ("拉斯特,拉斯的", "Rust"),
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
        userDefaults = .standard
        load()
    }

    /// Isolated in-memory initializer for unit testing without touching user data on disk.
    init(inMemoryRules: [DictionaryRule]) {
        self.fileURL = nil
        self.userDefaults = nil
        self.rules = inMemoryRules
    }

    func add(aliases: String, target: String) {
        let a = aliases.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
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
    /// When `frontmostApp` or `windowTitle` are supplied, matching workspace terms are placed first
    /// inside the 500-character budget.
    func buildHotwordContext(frontmostApp: String? = nil, windowTitle: String? = nil) -> String? {
        buildHotwordSnapshot(frontmostApp: frontmostApp, windowTitle: windowTitle)?.prompt
    }

    func buildHotwordSnapshot(frontmostApp: String? = nil, windowTitle: String? = nil) -> HotwordContextSnapshot? {
        var seen = Set<String>()
        var terms: [String] = []
        var totalChars = 0

        func tryAppend(_ rawTerm: String) {
            let trimmed = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 40 else { return }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { return }

            let addedChars = terms.isEmpty ? trimmed.count : (2 + trimmed.count)
            guard terms.count < 60 && totalChars + addedChars <= 500 else { return }
            seen.insert(key)
            terms.append(trimmed)
            totalChars += addedChars
        }

        let enabledTargets = rules
            .filter { $0.enabled }
            .map { $0.target.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let appClean = frontmostApp?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appLower = appClean.lowercased()
        let titleClean = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleLower = titleClean.lowercased()

        // 1. Always place the active frontmost app name first when it is a concise, meaningful name
        if !appClean.isEmpty && appClean.count <= 32 {
            let genericApps = Set(["finder", "访达", "loginwindow", "dock", "system settings", "系统设置"])
            if !genericApps.contains(appLower) {
                tryAppend(appClean)
            }
        }

        // 2. Prioritize enabled dictionary targets explicitly referenced in the active window title
        if !titleLower.isEmpty {
            for target in enabledTargets where titleLower.contains(target.lowercased()) {
                tryAppend(target)
            }
        }

        // 3. When working inside dev/agent apps, pin active project terms within budget
        let isDevApp = !appLower.isEmpty && Self.devAppKeywords.contains(where: { appLower.contains($0) })
        if isDevApp {
            let enabledLookup = Set(enabledTargets.map { $0.lowercased() })
            for term in Self.devWorkspacePriorityTerms {
                if enabledLookup.contains(term.lowercased()) || term == "LED" {
                    tryAppend(term)
                }
            }
        }

        // 4. Fill remaining budget with enabled dictionary targets in rule order
        for target in enabledTargets {
            tryAppend(target)
        }

        guard !terms.isEmpty else { return nil }
        return HotwordContextSnapshot(
            prompt: "Technical terms: " + terms.joined(separator: ", "),
            terms: terms
        )
    }

    /// Reads the current frontmost app name and (only if Accessibility is already granted)
    /// a lightweight window title with a strict 50ms AX IPC timeout so it never stalls or prompts.
    static func captureFrontmostContext() -> (appName: String?, windowTitle: String?) {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return (nil, nil)
        }
        let appName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        var title: String? = nil

        if AXIsProcessTrusted() {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, 0.05)
            var focusedValue: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(
                appElement,
                kAXFocusedWindowAttribute as CFString,
                &focusedValue
            )
            if err == .success, let windowElement = focusedValue, CFGetTypeID(windowElement) == AXUIElementGetTypeID() {
                let winEl = unsafeBitCast(windowElement, to: AXUIElement.self)
                AXUIElementSetMessagingTimeout(winEl, 0.05)
                var titleValue: CFTypeRef?
                let titleErr = AXUIElementCopyAttributeValue(
                    winEl,
                    kAXTitleAttribute as CFString,
                    &titleValue
                )
                if titleErr == .success, let str = titleValue as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        title = String(trimmed.prefix(120))
                    }
                }
            }
        }

        return (appName?.isEmpty == true ? nil : appName, title)
    }

    /// Applies enabled dictionary rules, phonetic fuzzy matching for non-dictionary misspellings,
    /// and lightweight contextual disambiguation ("cloud"->"Claude", "Oracle"->"Orca", "Redis"->"Readest", "拉玛"->"Ollama").
    func apply(to input: String) -> String {
        var text = input

        // 1. Exact/regex dictionary alias replacements (longer targets first so e.g. VoxtypeMac wins over Voxtype)
        let orderedRules = rules
            .filter { $0.enabled }
            .sorted { $0.target.count > $1.target.count }

        for rule in orderedRules {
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

        // 2. Phonetic fuzzy snap for non-dictionary English typos (e.g. "asuropic" -> "Anthropic", "orka" -> "Orca")
        text = applyPhoneticFuzzyMatch(to: text)

        // 3. Lightweight contextual disambiguation rules
        text = applyClaudeContextFix(to: text)
        text = applyOrcaContextFix(to: text)
        text = applyReadestContextFix(to: text)
        text = applyOllamaContextFix(to: text)

        return text
    }

    private func applyPhoneticFuzzyMatch(to input: String) -> String {
        let targets: [(target: String, lower: String, key: String)] = rules
            .filter { $0.enabled }
            .compactMap { rule in
                let t = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = t.lowercased()
                let allowedLength = t.count >= 5 || (t.count >= 4 && Self.shortPhoneticWhitelist.contains(lower))
                guard allowedLength, Self.isPureASCIIAlpha(t) else { return nil }
                return (t, lower, Self.phoneticKey(t))
            }
        guard !targets.isEmpty else { return input }

        let targetLowerSet = Set(targets.map(\.lower))
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])[A-Za-z]{4,}(?![A-Za-z0-9_])"#) else {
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
                // For 4-letter words, only snap against whitelisted 4-letter targets or very close 5-letter targets
                let pDist = Self.levenshtein(wordKey, cand.key)
                guard pDist <= 1 else { continue }
                let rawDist = Self.levenshtein(lower, cand.lower)
                let maxLen = max(lower.count, cand.lower.count)
                let sim = 1.0 - (Double(rawDist) / Double(max(1, maxLen)))
                if sim >= 0.64 && sim > bestScore {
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

    private func isTargetEnabled(_ targetName: String) -> Bool {
        rules.contains { $0.enabled && $0.target.caseInsensitiveCompare(targetName) == .orderedSame }
    }

    private func applyClaudeContextFix(to input: String) -> String {
        guard isTargetEnabled("Claude") else { return input }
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

    private func applyOrcaContextFix(to input: String) -> String {
        guard isTargetEnabled("Orca") else { return input }
        let lowerText = input.lowercased()
        guard lowerText.contains("oracle") else { return input }

        let dbExclusions = ["数据库", "database", "甲骨文", "pl/sql", "sql", "jdk", "jvm", "java"]
        if dbExclusions.contains(where: { lowerText.contains($0) }) {
            return input
        }

        let orcaContext = [
            "项目", "agent", "会话", "session", "worktree", "终端", "terminal",
            "bot", "对话", "任务", "分支", "worker", "子代理", "dispatch",
            "派发", "swarm", "voxtype", "readest", "claude", "codex", "gemini"
        ]
        guard orcaContext.contains(where: { lowerText.contains($0) }) else {
            return input
        }

        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![A-Za-z0-9_])oracle(?![A-Za-z0-9_])"#,
            options: [.caseInsensitive]
        ) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "Orca")
    }

    private func applyReadestContextFix(to input: String) -> String {
        guard isTargetEnabled("Readest") else { return input }
        let lowerText = input.lowercased()
        guard lowerText.contains("redis") else { return input }

        let cacheExclusions = ["缓存", "cache", "数据库", "cluster", "sentinel", "pubsub", "ttl", "memcache"]
        if cacheExclusions.contains(where: { lowerText.contains($0) }) {
            return input
        }

        let readestContext = [
            "kindle", "阅读", "电子书", "epub", "koreader", "verso", "同步",
            "书架", "书籍", "读书", "阅读器", "mobi", "azw3", "章节", "翻页", "批注"
        ]
        guard readestContext.contains(where: { lowerText.contains($0) }) else {
            return input
        }

        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![A-Za-z0-9_])redis(?![A-Za-z0-9_])"#,
            options: [.caseInsensitive]
        ) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "Readest")
    }

    private func applyOllamaContextFix(to input: String) -> String {
        guard isTargetEnabled("Ollama") else { return input }
        guard input.contains("拉玛") else { return input }

        let trimmed = input.trimmingCharacters(in: CharacterSet(charactersIn: " 。！？,.!?"))
        let isStandalone = (trimmed == "拉玛")
        let lowerText = input.lowercased()
        let ollamaContext = [
            "模型", "本地", "量化", "部署", "推理", "llm", "qwen", "deepseek",
            "llama", "ollama", "gguf", "mlx", "跑", "启动", "服务", "接口"
        ]
        guard isStandalone || ollamaContext.contains(where: { lowerText.contains($0) }) else {
            return input
        }

        guard let regex = try? NSRegularExpression(pattern: #"(?<![达喇巴塔])拉玛"#, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "Ollama")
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
        guard let fileURL, let userDefaults else { return }
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([DictionaryRule].self, from: data) {
            rules = decoded
            let version = userDefaults.integer(forKey: Self.seedVersionKey)
            if version < Self.currentSeedVersion {
                migrateToV3(fromVersion: version)
                userDefaults.set(Self.currentSeedVersion, forKey: Self.seedVersionKey)
                save()
            }
            return
        }

        rules = Self.defaultStarterRules.map {
            DictionaryRule(id: UUID(), aliases: $0.aliases, target: $0.target, enabled: true)
        }
        userDefaults.set(Self.currentSeedVersion, forKey: Self.seedVersionKey)
        save()
    }

    private func migrateToV3(fromVersion: Int) {
        // 1. Safely merge alias refinements on existing starter targets without deleting user customizations
        for idx in rules.indices {
            let targetLower = rules[idx].target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if fromVersion < 3 {
                switch targetLower {
                case "anthropic":
                    rules[idx].aliases = Self.ensureAliases(rules[idx].aliases, include: ["asuropic"])
                case "antigravity":
                    rules[idx].aliases = Self.ensureAliases(rules[idx].aliases, include: ["anti gravity"])
                case "openai":
                    rules[idx].aliases = Self.ensureAliases(rules[idx].aliases, include: ["open AI"])
                case "rust":
                    rules[idx].aliases = Self.removeAliases(rules[idx].aliases, remove: ["ru", "ra"])
                default:
                    break
                }
            }
        }

        // 2. Insert missing starter rules preserving their priority order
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

    private static func ensureAliases(_ raw: String, include: [String]) -> String {
        var list = raw
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var lowerSet = Set(list.map { $0.lowercased() })
        for alias in include where !lowerSet.contains(alias.lowercased()) {
            list.append(alias)
            lowerSet.insert(alias.lowercased())
        }
        return list.joined(separator: ",")
    }

    private static func removeAliases(_ raw: String, remove: Set<String>) -> String {
        let removeLower = Set(remove.map { $0.lowercased() })
        return raw
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !removeLower.contains($0.lowercased()) }
            .joined(separator: ",")
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(rules) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
