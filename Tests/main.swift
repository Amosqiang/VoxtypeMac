import Foundation

var passedCount = 0
var failedCount = 0

func assertTrue(_ condition: Bool, _ name: String, line: Int = #line) {
    if condition {
        passedCount += 1
    } else {
        failedCount += 1
        print("FAIL [line \(line)]: \(name)")
    }
}

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String, line: Int = #line) {
    if actual == expected {
        passedCount += 1
    } else {
        failedCount += 1
        print("FAIL [line \(line)]: \(name)\n  expected: \(expected)\n  actual:   \(actual)")
    }
}

func makeDefaultTestStore() -> DictionaryStore {
    let rules = DictionaryStore.defaultStarterRules.map {
        DictionaryRule(id: UUID(), aliases: $0.aliases, target: $0.target, enabled: true)
    }
    return DictionaryStore(inMemoryRules: rules)
}

func makeSine(freqHz: Double, amplitude: Float, durationSec: Double, sampleRate: Int = 16000) -> [Float] {
    let count = Int(Double(sampleRate) * durationSec)
    var out = [Float](repeating: 0, count: count)
    let w = 2.0 * Double.pi * freqHz / Double(sampleRate)
    for i in 0..<count {
        out[i] = amplitude * Float(sin(w * Double(i)))
    }
    return out
}

func rmsOf(_ slice: ArraySlice<Float>) -> Double {
    guard !slice.isEmpty else { return 0 }
    var sum = 0.0
    for s in slice {
        let d = Double(s)
        sum += d * d
    }
    return sqrt(sum / Double(slice.count))
}

// MARK: - 1. Prompt Leak Filtering
do {
    let targets = ["Claude", "Anthropic", "Sonnet", "Opus", "Orca", "Readest", "VoxtypeMac", "DeepSeek"]
    let ctx = "Technical terms: " + targets.joined(separator: ", ")

    assertTrue(TextCleaner.isHotwordPromptLeak(ctx, hotwordContext: ctx, dictionaryTargets: targets), "full prompt leak")
    assertTrue(TextCleaner.isHotwordPromptLeak("Vocabulary: Orca, Readest, Claude", hotwordContext: ctx, dictionaryTargets: targets), "vocabulary prefix leak")
    assertTrue(TextCleaner.isHotwordPromptLeak("Hotwords: Claude, Anthropic", hotwordContext: ctx, dictionaryTargets: targets), "hotwords prefix leak")
    assertTrue(TextCleaner.isHotwordPromptLeak("Claude, Anthropic, Sonnet, Opus, Orca", hotwordContext: ctx, dictionaryTargets: targets), "bare CSV leak")

    // Chunk-level embedded/trailing leak (29s+ double-split scenario)
    let embedded = "今天先把这个功能跑通，然后测一下延迟。Technical terms: Claude, Anthropic, Sonnet, Opus, Orca"
    assertEqual(
        TextCleaner.sanitizeChunk(embedded, hotwordContext: ctx, dictionaryTargets: targets),
        "今天先把这个功能跑通，然后测一下延迟。",
        "strip trailing chunk prompt leak"
    )

    let embeddedComma = "刚才说到这里，Technical terms: Claude, Anthropic, Sonnet"
    assertEqual(
        TextCleaner.sanitizeChunk(embeddedComma, hotwordContext: ctx, dictionaryTargets: targets),
        "刚才说到这里",
        "strip trailing chunk leak and dangling comma"
    )

    let fullChunkLeak = "<asr_text>Technical terms: Claude, Anthropic, Sonnet, Opus"
    assertEqual(
        TextCleaner.sanitizeChunk(fullChunkLeak, hotwordContext: ctx, dictionaryTargets: targets),
        "",
        "drop full chunk leak with control tag"
    )

    // Negative tests: normal sentences containing "technical" must NEVER be dropped or truncated
    let normalZh = "这个方案的 technical 细节已经确认没问题了。"
    assertTrue(!TextCleaner.isHotwordPromptLeak(normalZh, hotwordContext: ctx, dictionaryTargets: targets), "normal zh+technical not full leak")
    assertEqual(
        TextCleaner.sanitizeChunk(normalZh, hotwordContext: ctx, dictionaryTargets: targets),
        normalZh,
        "normal zh+technical preserved"
    )

    let normalEn = "The technical terms of the agreement look completely fair to us."
    assertTrue(!TextCleaner.isHotwordPromptLeak(normalEn, hotwordContext: ctx, dictionaryTargets: targets), "normal en technical terms not leak")
    assertEqual(
        TextCleaner.sanitizeChunk(normalEn, hotwordContext: ctx, dictionaryTargets: targets),
        normalEn,
        "normal en technical terms preserved"
    )
}

// MARK: - 2. Space-Split Acronym Merging
do {
    let cases: [(String, String)] = [
        ("L E D", "LED"),
        ("L E D 屏", "LED 屏"),
        ("A I", "AI"),
        ("A P P", "App"),
        ("A P I 接口", "API 接口"),
        ("C L I", "CLI"),
        ("O C X", "OCX"),
        ("K P W", "KPW"),
        ("插上 U S B 接口", "插上 USB 接口"),
        ("在 I O S 上测试", "在 iOS 上测试"),
        ("M D 文件", "MD 文件"),
        ("用 W P S 打开", "用 WPS 打开"),
        ("通过 S S H 连接", "通过 SSH 连接"),
        ("C P U 占用", "CPU 占用"),
        ("打开 O R C A", "打开 Orca"),
        ("用 R U F U S 刷盘", "用 Rufus 刷盘"),
        ("用 R U F U O S 刷盘", "用 Rufus 刷盘"),
        ("M C P 工具", "MCP 工具"),
        // Boundary counterexamples (MUST stay intact!)
        ("I am a developer", "I am a developer"),
        ("I have a book", "I have a book"),
        ("U 盘", "U 盘"),
        ("A 股", "A 股"),
        ("C 盘空间不够", "C 盘空间不够"),
        ("give me a B grade", "give me a B grade"),
        ("option a b", "option a b")
    ]
    for (input, expected) in cases {
        assertEqual(TextCleaner.mergeSpacedAcronyms(input), expected, "merge '\(input)'")
    }
}

// MARK: - 3. Dictionary, Contextual Disambiguation & Phonetic Fuzzy Match
do {
    let store = makeDefaultTestStore()

    // Orca aliases
    for variant in ["奥瑞卡", "奥瑞克", "奥瑞", "奥卡", "orec", "alrica", "auric", "O R C A"] {
        assertEqual(store.apply(to: "打开 \(variant) 看看"), "打开 Orca 看看", "Orca alias '\(variant)'")
    }
    // Orca context
    assertEqual(store.apply(to: "在这个项目里用 Oracle 跑 agent"), "在这个项目里用 Orca 跑 agent", "Oracle->Orca in agent context")
    assertEqual(store.apply(to: "公司用 Oracle 数据库存 SQL 数据"), "公司用 Oracle 数据库存 SQL 数据", "Oracle preserved in DB context")

    // Readest aliases & context
    assertEqual(store.apply(to: "试试瑞迪斯特"), "试试Readest", "Readest alias 瑞迪斯特")
    assertEqual(store.apply(to: "试试瑞斯特"), "试试Readest", "Readest alias 瑞斯特")
    assertEqual(store.apply(to: "我在 Kindle 上用 Redis 看电子书"), "我在 Kindle 上用 Readest 看电子书", "Redis->Readest in reading context")
    assertEqual(store.apply(to: "后端用 Redis 做缓存"), "后端用 Redis 做缓存", "Redis preserved in cache context")

    // VoxtypeMac
    assertEqual(store.apply(to: "优化 Vox Type Mac 的准确率"), "优化 VoxtypeMac 的准确率", "Vox Type Mac -> VoxtypeMac")
    assertEqual(store.apply(to: "优化 Voxtype Mac"), "优化 VoxtypeMac", "Voxtype Mac -> VoxtypeMac")
    assertEqual(store.apply(to: "打开沃克斯泰普Mac"), "打开VoxtypeMac", "沃克斯泰普Mac -> VoxtypeMac")

    // Ollama
    assertEqual(store.apply(to: "用欧拉玛跑模型"), "用Ollama跑模型", "欧拉玛 -> Ollama")
    assertEqual(store.apply(to: "本地用拉玛跑量化模型"), "本地用Ollama跑量化模型", "拉玛 -> Ollama in model context")
    assertEqual(store.apply(to: "拉玛"), "Ollama", "standalone 拉玛 -> Ollama")
    assertEqual(store.apply(to: "去参观巴拉玛"), "去参观巴拉玛", "巴拉玛 preserved")

    // Rufus / Anthropic / Antigravity / OpenAI / Rust
    assertEqual(store.apply(to: "R U F U S"), "Rufus", "R U F U S -> Rufus")
    assertEqual(store.apply(to: "R U F U O S"), "Rufus", "R U F U O S -> Rufus")
    assertEqual(store.apply(to: "using asuropic"), "using Anthropic", "asuropic -> Anthropic")
    assertEqual(store.apply(to: "using asropic"), "using Anthropic", "asropic -> Anthropic")
    assertEqual(store.apply(to: "open anti gravity"), "open Antigravity", "anti gravity -> Antigravity")
    assertEqual(store.apply(to: "call open AI"), "call OpenAI", "open AI -> OpenAI")
    assertEqual(store.apply(to: "学拉斯特"), "学Rust", "拉斯特 -> Rust")
    assertEqual(store.apply(to: "say ru and ra"), "say ru and ra", "bare ru/ra no longer replaced with Rust")

    // Pure phonetic fuzzy match (no alias) for asuropic -> Anthropic (sim=0.667 >= 0.64) and len-4 Orca whitelist
    let fuzzyOnlyStore = DictionaryStore(inMemoryRules: [
        DictionaryRule(id: UUID(), aliases: "", target: "Anthropic", enabled: true),
        DictionaryRule(id: UUID(), aliases: "", target: "Orca", enabled: true),
        DictionaryRule(id: UUID(), aliases: "", target: "Opus", enabled: true),
        DictionaryRule(id: UUID(), aliases: "", target: "Neon", enabled: true)
    ])
    assertEqual(fuzzyOnlyStore.apply(to: "using asuropic api"), "using Anthropic api", "fuzzy asuropic -> Anthropic without alias")
    assertEqual(fuzzyOnlyStore.apply(to: "check Orka app"), "check Orca app", "fuzzy len-4 Orka -> Orca")
    assertEqual(fuzzyOnlyStore.apply(to: "oral history is open"), "oral history is open", "valid English words not corrupted")
}

// MARK: - 4. Dynamic Context Hotwords
do {
    let store = makeDefaultTestStore()
    let orcaSnap = store.buildHotwordSnapshot(frontmostApp: "Orca", windowTitle: "VoxtypeMac - Terminal")
    assertTrue(orcaSnap != nil, "orca hotword snapshot exists")
    if let snap = orcaSnap {
        assertTrue(snap.prompt.hasPrefix("Technical terms: "), "prompt prefix")
        assertTrue(snap.terms.first == "Orca", "frontmost app Orca pinned first")
        assertTrue(snap.terms.prefix(5).contains("VoxtypeMac"), "window title term promoted")
        assertTrue(snap.terms.prefix(12).contains("Readest"), "dev workspace term Readest prioritized")
        assertTrue(snap.terms.prefix(12).contains("LED"), "LED prioritized in dev app")
        let bodyLen = snap.prompt.replacingOccurrences(of: "Technical terms: ", with: "").count
        assertTrue(bodyLen <= 500, "hotword body <= 500 chars (\(bodyLen))")
    }
}

// MARK: - 5. Audio DSP Front-End
do {
    // 5a. 80 Hz HPF removes DC offset and attenuates 30 Hz hum while preserving 500 Hz tone
    let dcSignal = [Float](repeating: 0.25, count: 16000)
    let dcFiltered = AudioProcessor.highPassFilter(dcSignal, sampleRate: 16000)
    let dcTailRms = rmsOf(dcFiltered[8000..<16000])
    assertTrue(dcTailRms < 0.005, "HPF eliminates DC offset (tailRms=\(dcTailRms))")

    let hum30 = makeSine(freqHz: 30, amplitude: 0.2, durationSec: 1.0)
    let humFiltered = AudioProcessor.highPassFilter(hum30, sampleRate: 16000)
    let humAtten = rmsOf(humFiltered[8000..<16000]) / rmsOf(hum30[8000..<16000])
    assertTrue(humAtten < 0.2, "HPF attenuates 30 Hz hum strongly (ratio=\(humAtten))")

    let tone500 = makeSine(freqHz: 500, amplitude: 0.1, durationSec: 1.0)
    let toneFiltered = AudioProcessor.highPassFilter(tone500, sampleRate: 16000)
    let toneRatio = rmsOf(toneFiltered[8000..<16000]) / rmsOf(tone500[8000..<16000])
    assertTrue(toneRatio > 0.95, "HPF preserves 500 Hz voice band (ratio=\(toneRatio))")

    // 5b. Quiet speech + single keyboard spike: spike must NOT disable P90 AGC, output must NOT clip
    var quietWithSpike = [Float](repeating: 0, count: 32000) // 2.0s
    let quietTone = makeSine(freqHz: 440, amplitude: 0.025, durationSec: 0.8) // -32 dBFS peak
    // Insert two quiet speech bursts surrounded by near-silence (realistic pause -> SNR >= 6 dB)
    for i in 0..<quietTone.count {
        quietWithSpike[3200 + i] = quietTone[i]
        quietWithSpike[17600 + i] = quietTone[i]
    }
    // Single loud keyboard click spike (peak = 0.85)
    quietWithSpike[1000] = 0.85
    quietWithSpike[1001] = -0.60

    let gateQuiet = AudioProcessor.evaluateSpeechGate(quietWithSpike, sampleRate: 16000)
    assertTrue(gateQuiet.passed, "quiet speech passes gate")

    let (processed, metrics) = AudioProcessor.preprocessForASR(quietWithSpike, sampleRate: 16000)
    assertTrue(metrics.agcGainDb >= 10.0, "spike does NOT disable P90 AGC (gainDb=\(metrics.agcGainDb))")
    let speechOutRms = rmsOf(processed[4000..<12000])
    assertTrue(speechOutRms > 0.06, "quiet speech amplified meaningfully (outRms=\(speechOutRms))")
    let maxAbs = processed.map { abs($0) }.max() ?? 0
    assertTrue(maxAbs <= 0.9801, "soft-knee limiter prevents clipping (maxAbs=\(maxAbs))")

    // 5c. Soft-knee limiter linearity & asymptotic bound
    assertEqual(AudioProcessor.softLimit(0.5), 0.5, "softLimit linear below knee")
    assertTrue(abs(AudioProcessor.softLimit(5.0)) < 0.9801, "softLimit asymptotically bounded")

    // 5d. Pure digital silence MUST be rejected with dropReason
    let silence = [Float](repeating: 0, count: 16000)
    let gateSilence = AudioProcessor.evaluateSpeechGate(silence, sampleRate: 16000)
    assertTrue(!gateSilence.passed, "pure silence rejected")
    assertTrue(gateSilence.dropReason != nil, "silence dropReason recorded")

    // 5e. Steady flat broadband hiss (P90 - P10 < 6 dB) gets noise-floor protection
    var seed: UInt64 = 42
    var flatHiss = [Float](repeating: 0, count: 32000)
    for i in 0..<flatHiss.count {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let u = Float(Double(seed >> 33) / Double(1 << 31) - 1.0)
        flatHiss[i] = u * 0.015
    }
    let (_, hissMetrics) = AudioProcessor.preprocessForASR(flatHiss, sampleRate: 16000)
    assertTrue(hissMetrics.snrDb < 6.0, "synthetic hiss SNR < 6 dB (\(hissMetrics.snrDb))")
    assertTrue(hissMetrics.agcGainDb < 6.0, "noise-floor protection caps hiss boost (gainDb=\(hissMetrics.agcGainDb))")
}

// MARK: - 6. HistoryStore Backward Compatibility & AudioCacheStore Ring Buffer
do {
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("voxtype_test_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    // Legacy JSON record without any new Optional fields
    let historyURL = tmpDir.appendingPathComponent("history.json")
    let legacyJSON = """
    [
      {
        "id": "11111111-1111-1111-1111-111111111111",
        "timestamp": "2026-12-20T14:55:00Z",
        "text": "hello world",
        "rawText": "hello world",
        "durationSec": 2.5,
        "inferMs": 120,
        "language": "auto",
        "mode": "toggle"
      }
    ]
    """.data(using: .utf8)!
    try legacyJSON.write(to: historyURL)

    let hs = HistoryStore(fileURL: historyURL)
    assertEqual(hs.entries.count, 1, "legacy history decoded cleanly")
    assertEqual(hs.entries[0].text, "hello world", "legacy text preserved")
    assertTrue(hs.entries[0].peakDb == nil && hs.entries[0].correctedText == nil, "optional fields default nil")

    let entryId = hs.entries[0].id
    hs.updateCorrection(id: entryId, correctedText: "Hello, world!")
    assertEqual(hs.entries[0].text, "hello world", "updateCorrection never overwrites text")
    assertEqual(hs.entries[0].rawText, "hello world", "updateCorrection never overwrites rawText")
    assertEqual(hs.entries[0].correctedText, "Hello, world!", "correctedText stored")

    // Re-load from disk to confirm persistence
    let hs2 = HistoryStore(fileURL: historyURL)
    assertEqual(hs2.entries[0].correctedText, "Hello, world!", "correctedText persisted to disk")

    // WAV encoding header check
    let sampleTone = makeSine(freqHz: 440, amplitude: 0.2, durationSec: 0.1)
    let wavData = AudioCacheStore.encodeWavPCM16(samples: sampleTone, sampleRate: 16000)
    assertTrue(wavData != nil, "WAV encoded")
    if let wavData {
        assertEqual(wavData.count, 44 + sampleTone.count * 2, "WAV exact byte length")
        assertEqual(String(data: wavData.subdata(in: 0..<4), encoding: .ascii), "RIFF", "RIFF header")
        assertEqual(String(data: wavData.subdata(in: 8..<12), encoding: .ascii), "WAVE", "WAVE header")
    }

    // FIFO ring buffer cap check (max 3 files, write 5)
    let cacheDir = tmpDir.appendingPathComponent("AudioCache", isDirectory: true)
    let cache = AudioCacheStore(baseDir: cacheDir, maxRecentFiles: 3, maxRecentBytes: 10 * 1024 * 1024)
    var ids: [UUID] = []
    for _ in 0..<5 {
        let id = UUID()
        ids.append(id)
        cache.storeSync(id: id, samples: sampleTone, sampleRate: 16000)
        Thread.sleep(forTimeInterval: 0.02)
    }
    assertTrue(!cache.hasCachedAudio(for: ids[0]), "oldest clip #0 evicted")
    assertTrue(!cache.hasCachedAudio(for: ids[1]), "oldest clip #1 evicted")
    assertTrue(cache.hasCachedAudio(for: ids[2]), "recent clip #2 kept")
    assertTrue(cache.hasCachedAudio(for: ids[3]), "recent clip #3 kept")
    assertTrue(cache.hasCachedAudio(for: ids[4]), "recent clip #4 kept")

    // Dropped-then-rerecorded within 10s archives clip into AudioCache/flagged/
    let dropMetrics = AudioProcessor.evaluateSpeechGate(sampleTone, sampleRate: 16000).metrics
    cache.recordDroppedClip(
        samples: sampleTone,
        sampleRate: 16000,
        metrics: dropMetrics,
        dropReason: "below_speech_threshold",
        frontmostApp: "Orca",
        modelVariant: "qwen3-1.7b-4bit"
    )
    cache.handleRecordingStarted(now: Date().addingTimeInterval(2.5))
    // Give utility queue a moment to write flagged clip
    Thread.sleep(forTimeInterval: 0.2)
    let flaggedFiles = (try? FileManager.default.contentsOfDirectory(atPath: cache.flaggedDir.path)) ?? []
    assertTrue(flaggedFiles.contains { $0.hasPrefix("dropped-") && $0.hasSuffix(".wav") }, "dropped clip archived as wav within 10s")
    assertTrue(flaggedFiles.contains { $0.hasPrefix("dropped-") && $0.hasSuffix(".json") }, "dropped clip metadata archived as json within 10s")
} catch {
    failedCount += 1
    print("FAIL: unexpected error: \(error)")
}

// MARK: - 7. LLMCorrector Guardrails, Privacy, Key Resolution & Mock Timeout
final class MockLLMURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var delaySeconds: TimeInterval = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let delay = Self.delaySeconds
        let handler = Self.handler
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            guard let handler else { return }
            do {
                let (resp, data) = try handler(self.request)
                self.client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}
}

do {
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("voxtype_llm_test_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let secretsURL = tmpDir.appendingPathComponent("secrets.json")
    try #"{"deepseek_api_key":"test-file-key-placeholder"}"#.data(using: .utf8)!.write(to: secretsURL)

    let mockConfig = URLSessionConfiguration.ephemeral
    mockConfig.protocolClasses = [MockLLMURLProtocol.self]
    let mockSession = URLSession(configuration: mockConfig)

    var cfg = LLMCorrectionConfig()
    cfg.endpointURL = URL(string: "https://mock.deepseek.local/chat/completions")!
    cfg.timeoutSeconds = 0.25
    cfg.secretsFileURL = secretsURL
    let corrector = LLMCorrector(config: cfg, session: mockSession)

    // 7a. Key resolution precedence: env overrides secrets file; missing file returns nil
    assertEqual(corrector.resolveAPIKey(environment: [:]), "test-file-key-placeholder", "reads key from secrets file")
    assertEqual(corrector.resolveAPIKey(environment: ["DEEPSEEK_API_KEY": "env-key-placeholder"]), "env-key-placeholder", "env key overrides file")
    var missingCfg = cfg
    missingCfg.secretsFileURL = tmpDir.appendingPathComponent("does_not_exist.json")
    let missingCorrector = LLMCorrector(config: missingCfg, session: mockSession)
    assertTrue(missingCorrector.resolveAPIKey(environment: [:]) == nil, "missing secrets file returns nil")

    // 7b. Privacy & trigger policy checks
    assertEqual(
        corrector.evaluateTriggerPolicy(cleanText: "我在用 Redis 看书", enabled: true, frontmostApp: "1Password", bundleId: "com.1password.1password", isSecureField: false),
        "sensitive_app",
        "1Password skipped"
    )
    assertEqual(
        corrector.evaluateTriggerPolicy(cleanText: "我在用 Redis 看书", enabled: true, frontmostApp: "钥匙串访问", bundleId: "com.apple.keychainaccess", isSecureField: false),
        "sensitive_app",
        "Keychain skipped"
    )
    assertEqual(
        corrector.evaluateTriggerPolicy(cleanText: "我在用 Redis 看书", enabled: true, frontmostApp: "Safari", bundleId: "com.apple.Safari", isSecureField: true),
        "secure_field",
        "secure password field skipped"
    )
    assertEqual(
        corrector.evaluateTriggerPolicy(cleanText: "好的", enabled: true, frontmostApp: "Orca", bundleId: nil, isSecureField: false),
        "too_short",
        "short filler phrase skipped"
    )
    assertEqual(
        corrector.evaluateTriggerPolicy(cleanText: "我在用 Redis 同步 Kindle 和 Oracle 的对话", enabled: true, frontmostApp: "Orca", bundleId: nil, isSecureField: false),
        nil,
        "mixed Chinese-English triggers LLM"
    )

    // 7c. Guardrails: valid corrections pass
    let g1 = corrector.validateOutput(
        rawOutput: "我在用 Readest 同步 Kindle 和 Orca 的对话",
        against: "我在用 Redis 同步 Kindle 和 Oracle 的对话"
    )
    assertTrue(g1.accepted, "Redis->Readest & Oracle->Orca accepted")

    let g2 = corrector.validateOutput(
        rawOutput: "```text\nPlease finish Codex on time today\n```",
        against: "Please finish codexontime today"
    )
    assertTrue(g2.accepted, "codexontime fix accepted after stripping code fence")
    assertEqual(g2.cleanedOutput, "Please finish Codex on time today", "code fence stripped cleanly")

    let gQuote = corrector.validateOutput(
        rawOutput: "\"我在用 Readest 看电子书\"",
        against: "我在用 Redis 看电子书"
    )
    assertTrue(gQuote.accepted && gQuote.cleanedOutput == "我在用 Readest 看电子书", "wrapping quotes stripped")

    // 7d. Guardrails: reject length ratio violations & hallucinated answers
    let gTooShort = corrector.validateOutput(rawOutput: "你好", against: "我在用 Redis 同步 Kindle 和 Oracle 的对话")
    assertTrue(!gTooShort.accepted, "truncated output rejected by length ratio")

    let gTooLong = corrector.validateOutput(
        rawOutput: "这是一个非常非常长的回答，完全不是原始语音转写的内容，而是模型擅自扩写了整整一句话并且解释了原因。",
        against: "我在用 Redis 同步 Kindle 的对话"
    )
    assertTrue(!gTooLong.accepted, "expanded output rejected by length ratio")

    let gOffTopic = corrector.validateOutput(
        rawOutput: "你好！我可以帮你同步 Kindle 和 Readest 的数据。",
        against: "我在用 Redis 同步 Kindle 和 Oracle 的对话"
    )
    assertTrue(!gOffTopic.accepted, "hallucinated answer rejected by similarity")

    // 7e. End-to-end mock async call: normal success
    MockLLMURLProtocol.delaySeconds = 0.01
    MockLLMURLProtocol.handler = { req in
        if let bodyData = req.httpBody,
           let obj = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
           let thinking = obj["thinking"] as? [String: Any],
           let thinkingType = thinking["type"] as? String {
            assertEqual(thinkingType, "disabled", "deepseek-flash sends thinking=disabled")
        }
        let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let body = #"{"choices":[{"message":{"content":"我在用 Readest 同步 Kindle 和 Orca 的对话"}}],"usage":{"prompt_tokens":120,"prompt_cache_hit_tokens":96}}"#.data(using: .utf8)!
        return (resp, body)
    }
    var mockResult: LLMCorrectionResult?
    let sema1 = DispatchSemaphore(value: 0)
    corrector.correct(
        cleanText: "我在用 Redis 同步 Kindle 和 Oracle 的对话",
        enabled: true,
        frontmostApp: "Orca",
        bundleId: "com.orca.app",
        isSecureField: false,
        hotwordTerms: ["Orca", "Readest", "Kindle"]
    ) { res in
        mockResult = res
        sema1.signal()
    }
    let deadline1 = Date().addingTimeInterval(1.0)
    while mockResult == nil && Date() < deadline1 {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    assertTrue(mockResult?.postCorrected == true && mockResult?.changed == true, "mock LLM success sets postCorrected & changed")
    assertEqual(mockResult?.finalText, "我在用 Readest 同步 Kindle 和 Orca 的对话", "mock LLM returns corrected text")
    assertEqual(mockResult?.cacheHitTokens, 96, "cache hit tokens parsed")

    // 7f. End-to-end mock async call: timeout falls back gracefully
    MockLLMURLProtocol.delaySeconds = 0.6
    var timeoutResult: LLMCorrectionResult?
    corrector.correct(
        cleanText: "我在用 Redis 同步 Kindle 和 Oracle 的对话",
        enabled: true,
        frontmostApp: "Orca",
        bundleId: "com.orca.app",
        isSecureField: false,
        hotwordTerms: ["Orca", "Readest"]
    ) { res in
        timeoutResult = res
    }
    let deadline2 = Date().addingTimeInterval(1.0)
    while timeoutResult == nil && Date() < deadline2 {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    assertTrue(timeoutResult?.postCorrected == false, "timeout does not mark postCorrected")
    assertEqual(timeoutResult?.reason, "timeout", "timeout reason recorded")
    assertEqual(timeoutResult?.finalText, "我在用 Redis 同步 Kindle 和 Oracle 的对话", "timeout falls back to original text")
    _ = sema1

    // 7g. Fixed system prompt stays static & glossary goes in user message
    let msg = corrector.buildUserMessage(cleanText: "hello", frontmostApp: "Orca", hotwordTerms: ["Orca", "Readest"])
    assertTrue(msg.contains("App: Orca") && msg.contains("Terms: Orca, Readest"), "user message carries dynamic context")
    assertTrue(!LLMCorrector.fixedSystemPrompt.contains("Orca"), "system prompt stays fixed for caching")
} catch {
    failedCount += 1
    print("FAIL: LLMCorrector test error: \(error)")
}

print("\nTests finished: \(passedCount) passed, \(failedCount) failed")
exit(failedCount == 0 ? 0 : 1)
