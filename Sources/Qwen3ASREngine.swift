import Foundation
import MLXASR

enum ASRModelVariant: String, CaseIterable {
    case qwen3_8bit = "qwen3-1.7b-8bit"
    case qwen3_4bit = "qwen3-1.7b-4bit"

    var folderName: String {
        switch self {
        case .qwen3_8bit: return "Qwen3-ASR-1.7B-8bit"
        case .qwen3_4bit: return "Qwen3-ASR-1.7B-4bit"
        }
    }

    var label: String {
        switch self {
        case .qwen3_8bit: return "8-bit (推荐 · 更高精度)"
        case .qwen3_4bit: return "4-bit (轻量 · 更省内存)"
        }
    }

    var shortLabel: String {
        switch self {
        case .qwen3_8bit: return "8-bit"
        case .qwen3_4bit: return "4-bit"
        }
    }
}

final class Qwen3ASREngine {
    private let lock = NSLock()
    private var stt: Qwen3ASRSTT?
    private var loadTask: Task<Qwen3ASRSTT, Error>?
    private var savedModelDir: URL?
    private var savedLanguage: String = "auto"

    private(set) var isLoaded: Bool = false
    private(set) var isConfigured: Bool = false
    private(set) var activeVariant: ASRModelVariant = .qwen3_8bit

    /// Kept for compatibility with default callers referencing the current model variant string.
    var activeVariantId: String {
        lock.lock()
        let v = activeVariant
        lock.unlock()
        return v.rawValue
    }

    private static let requiredFiles = [
        "config.json",
        "model.safetensors",
        "vocab.json",
        "merges.txt"
    ]

    static func modelsRootDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Voxtype", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    static func isValidModelDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        return requiredFiles.allSatisfy { fileName in
            fm.fileExists(atPath: url.appendingPathComponent(fileName).path)
        }
    }

    static func availableVariants() -> [ASRModelVariant] {
        guard let root = modelsRootDirectory() else { return [] }
        return ASRModelVariant.allCases.filter {
            isValidModelDirectory(root.appendingPathComponent($0.folderName, isDirectory: true))
        }
    }

    /// Locates the preferred Qwen3-ASR MLX model directory, seamlessly falling back
    /// to the other installed variant (e.g. `4-bit` when `8-bit` is missing) or bundled resources.
    static func resolveModelDirectory(preferred: ASRModelVariant = .qwen3_8bit) -> (url: URL, variant: ASRModelVariant)? {
        let root = modelsRootDirectory()
        let fallbackVariant: ASRModelVariant = (preferred == .qwen3_8bit) ? .qwen3_4bit : .qwen3_8bit
        let candidates: [(URL?, ASRModelVariant)] = [
            (root?.appendingPathComponent(preferred.folderName, isDirectory: true), preferred),
            (root?.appendingPathComponent(fallbackVariant.folderName, isDirectory: true), fallbackVariant),
            (Bundle.main.resourceURL?.appendingPathComponent("model", isDirectory: true), fallbackVariant)
        ]

        for (candidate, variant) in candidates {
            if let url = candidate, isValidModelDirectory(url) {
                return (url, variant)
            }
        }
        return nil
    }

    func setLanguage(_ language: String) {
        lock.lock()
        savedLanguage = language
        lock.unlock()
        VoxtypeLogger.shared.log("Qwen3-ASR language updated to: \(language)")
    }

    func configureAndLoad(modelDir: URL,
                          variant: ASRModelVariant = .qwen3_8bit,
                          language: String = "auto",
                          completion: @escaping (Result<TimeInterval, Error>) -> Void) {
        lock.lock()
        let changedDir = (savedModelDir != modelDir)
        savedModelDir = modelDir
        savedLanguage = language
        activeVariant = variant
        isConfigured = true
        if let existing = stt, !changedDir {
            lock.unlock()
            DispatchQueue.main.async { completion(.success(0)) }
            _ = existing
            return
        }
        let taskToCancel = changedDir ? loadTask : nil
        if changedDir {
            loadTask = nil
            stt = nil
            isLoaded = false
        }
        let task = getOrStartLoadTaskLocked(modelDir: modelDir, variant: variant)
        lock.unlock()

        taskToCancel?.cancel()
        if changedDir {
            Qwen3ASRSTT.flushMemoryPool()
        }

        let start = Date()
        Task.detached(priority: .userInitiated) {
            do {
                _ = try await task.value
                let elapsed = Date().timeIntervalSince(start)
                DispatchQueue.main.async { completion(.success(elapsed)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// Pre-warms the MLX model in the background (e.g. when user presses Option to speak)
    /// so reload overlaps with speaking duration.
    func ensureLoadedInBackground() {
        lock.lock()
        guard isConfigured, !isLoaded, loadTask == nil, let dir = savedModelDir else {
            lock.unlock()
            return
        }
        _ = getOrStartLoadTaskLocked(modelDir: dir, variant: activeVariant)
        lock.unlock()
    }

    /// Drops the model instance and flushes MLX's Metal buffer pool so ~1.6 GB RAM returns to macOS.
    func unload(completion: (() -> Void)? = nil) {
        lock.lock()
        let taskToCancel = loadTask
        loadTask = nil
        let hadModel = (stt != nil)
        stt = nil
        isLoaded = false
        lock.unlock()

        taskToCancel?.cancel()
        if hadModel || taskToCancel != nil {
            Qwen3ASRSTT.flushMemoryPool()
            VoxtypeLogger.shared.log("Qwen3-ASR unloaded and MLX Metal pool flushed")
        }

        if let cb = completion {
            DispatchQueue.main.async { cb() }
        }
    }

    func transcribe(samples: [Float],
                    sampleRate: Int = 16000,
                    hotwordSnapshot: HotwordContextSnapshot? = nil,
                    completion: @escaping (String?, TimeInterval, AudioMetrics) -> Void) {
        let emptyMetrics = AudioProcessor.analyze([], sampleRate: sampleRate)
        guard !samples.isEmpty else {
            DispatchQueue.main.async { completion(nil, 0, emptyMetrics) }
            return
        }

        lock.lock()
        let currentSTT = stt
        let existingTask = loadTask
        let dir = savedModelDir
        let configured = isConfigured
        let langCode = savedLanguage
        let currentVariant = activeVariant
        let taskToAwait: Task<Qwen3ASRSTT, Error>?
        if currentSTT != nil {
            taskToAwait = nil
        } else if let existingTask {
            taskToAwait = existingTask
        } else if configured, let dir {
            taskToAwait = getOrStartLoadTaskLocked(modelDir: dir, variant: currentVariant)
        } else {
            taskToAwait = nil
        }
        lock.unlock()

        guard currentSTT != nil || taskToAwait != nil else {
            DispatchQueue.main.async { completion(nil, 0, emptyMetrics) }
            return
        }

        let mappedLang = Self.mapQwenLanguage(langCode)
        let resolvedSnapshot = hotwordSnapshot ?? DictionaryStore.shared.buildHotwordSnapshot()
        let hotwordContext = resolvedSnapshot?.prompt
        let hotwordTargets = resolvedSnapshot?.terms

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(nil, 0, emptyMetrics) }
                return
            }

            let activeSTT: Qwen3ASRSTT
            if let ready = currentSTT {
                activeSTT = ready
            } else if let task = taskToAwait {
                do {
                    activeSTT = try await task.value
                } catch {
                    VoxtypeLogger.shared.log("Qwen3-ASR reload failed before transcribe: \(error.localizedDescription)")
                    DispatchQueue.main.async { completion(nil, 0, emptyMetrics) }
                    return
                }
            } else {
                DispatchQueue.main.async { completion(nil, 0, emptyMetrics) }
                return
            }

            let start = Date()
            let (normalized, metrics) = AudioProcessor.preprocessForASR(samples, sampleRate: sampleRate)
            let chunks = Self.splitOnSilence(normalized, sampleRate: sampleRate)
            let padCount = Int(Double(sampleRate) * 0.2) // 200ms leading & trailing silence padding
            let silencePad = [Float](repeating: 0.0, count: padCount)

            var segments: [String] = []
            for (chunkIndex, chunk) in chunks.enumerated() {
                // Only skip virtually dead/empty chunks after splitOnSilence so soft trailing sentences are preserved.
                guard chunk.count >= 400, Self.chunkPeak(chunk) >= 0.0005 else {
                    VoxtypeLogger.shared.log("Skipped empty split chunk #\(chunkIndex) (samples=\(chunk.count))")
                    continue
                }
                var padded: [Float] = []
                padded.reserveCapacity(chunk.count + padCount * 2)
                padded.append(contentsOf: silencePad)
                padded.append(contentsOf: chunk)
                padded.append(contentsOf: silencePad)

                do {
                    let result = try await activeSTT.transcribe(
                        audio: padded,
                        language: mappedLang,
                        context: hotwordContext
                    )
                    let rawChunk = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let sanitized = TextCleaner.sanitizeChunk(
                        rawChunk,
                        hotwordContext: hotwordContext,
                        dictionaryTargets: hotwordTargets
                    )
                    if rawChunk != sanitized {
                        VoxtypeLogger.shared.log("Chunk #\(chunkIndex) hotword leak filtered (len \(rawChunk.count) -> \(sanitized.count))")
                    }
                    if !sanitized.isEmpty {
                        segments.append(sanitized)
                    }
                } catch {
                    VoxtypeLogger.shared.log("Qwen3-ASR transcribe error: \(error.localizedDescription)")
                }
            }

            let elapsed = Date().timeIntervalSince(start)
            let combined = Self.joinSegments(segments)
            _ = self

            DispatchQueue.main.async {
                completion(combined.isEmpty ? nil : combined, elapsed, metrics)
            }
        }
    }

    // MARK: - Private Loading

    private func getOrStartLoadTaskLocked(modelDir: URL, variant: ASRModelVariant) -> Task<Qwen3ASRSTT, Error> {
        if let existing = loadTask {
            return existing
        }
        let start = Date()
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> Qwen3ASRSTT in
            let loaded = try await Qwen3ASRSTT.loadWithWarmup(from: modelDir)
            try Task.checkCancellation()
            let elapsed = Date().timeIntervalSince(start)
            VoxtypeLogger.shared.log("\(variant.folderName) loaded & warmed up in \(Int(elapsed * 1000))ms")
            if let self {
                self.lock.lock()
                self.stt = loaded
                self.activeVariant = variant
                self.isLoaded = true
                self.loadTask = nil
                self.lock.unlock()
            }
            return loaded
        }
        loadTask = task

        Task.detached(priority: .utility) { [weak self] in
            do {
                _ = try await task.value
            } catch {
                if let self {
                    self.lock.lock()
                    if self.loadTask == task {
                        self.loadTask = nil
                        self.isLoaded = false
                    }
                    self.lock.unlock()
                }
                if !(error is CancellationError) {
                    VoxtypeLogger.shared.log("Qwen3-ASR load failed: \(error.localizedDescription)")
                }
            }
        }

        return task
    }

    // MARK: - Audio & Text Helpers

    private static func mapQwenLanguage(_ code: String) -> String? {
        switch code.lowercased() {
        case "zh", "chinese": return "Chinese"
        case "en", "english": return "English"
        default: return nil // "auto": native Chinese-English code-switching
        }
    }

    /// Checks whether audio likely contains human speech using the 80 Hz HPF + relaxed noise-floor-aware gate.
    static func hasLikelySpeech(_ samples: [Float], sampleRate: Int = 16000) -> Bool {
        AudioProcessor.evaluateSpeechGate(samples, sampleRate: sampleRate).passed
    }

    private static func chunkPeak(_ samples: [Float]) -> Float {
        var peak: Float = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
        }
        return peak
    }

    /// Splits audio longer than 25s at the lowest-RMS 100ms window between 18s and 25s
    /// to avoid cutting English words in half.
    private static func splitOnSilence(_ samples: [Float], sampleRate: Int) -> [[Float]] {
        let maxChunk = sampleRate * 25
        let searchStartOffset = sampleRate * 18
        let windowLen = max(1, sampleRate / 10) // 100ms

        if samples.count <= maxChunk {
            return [samples]
        }

        var chunks: [[Float]] = []
        var offset = 0
        while offset < samples.count {
            let remaining = samples.count - offset
            if remaining <= maxChunk {
                chunks.append(Array(samples[offset..<samples.count]))
                break
            }

            let searchStart = offset + searchStartOffset
            let searchEnd = offset + maxChunk - windowLen
            var bestCut = offset + maxChunk
            var lowestEnergy = Float.greatestFiniteMagnitude

            var pos = searchStart
            while pos <= searchEnd {
                var sumSq: Float = 0
                let endPos = min(samples.count, pos + windowLen)
                for i in pos..<endPos {
                    let v = samples[i]
                    sumSq += v * v
                }
                if sumSq < lowestEnergy {
                    lowestEnergy = sumSq
                    bestCut = pos + (endPos - pos) / 2
                }
                pos += windowLen
            }

            chunks.append(Array(samples[offset..<bestCut]))
            offset = bestCut
        }
        return chunks
    }

    private static func joinSegments(_ segments: [String]) -> String {
        guard let first = segments.first else { return "" }
        var result = first
        for seg in segments.dropFirst() {
            guard let lastScalar = result.unicodeScalars.last,
                  let nextScalar = seg.unicodeScalars.first else {
                result += seg
                continue
            }
            if isASCIIAlphaNum(lastScalar) && isASCIIAlphaNum(nextScalar) {
                result += " " + seg
            } else {
                result += seg
            }
        }
        return result
    }

    private static func isASCIIAlphaNum(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }
}
