import Foundation
import MLXASR

final class Qwen3ASREngine {
    private let lock = NSLock()
    private var stt: Qwen3ASRSTT?
    private var loadTask: Task<Qwen3ASRSTT, Error>?
    private var savedModelDir: URL?
    private var savedLanguage: String = "auto"

    private(set) var isLoaded: Bool = false
    private(set) var isConfigured: Bool = false

    private static let modelFolderName = "Qwen3-ASR-1.7B-4bit"
    private static let requiredFiles = [
        "config.json",
        "model.safetensors",
        "vocab.json",
        "merges.txt"
    ]

    /// Locates the local Qwen3-ASR-1.7B-4bit model directory.
    /// Prefers `~/Library/Application Support/Voxtype/Models/Qwen3-ASR-1.7B-4bit`,
    /// falling back to `Voxtype.app/Contents/Resources/model` if bundled.
    static func resolveModelDirectory() -> URL? {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let candidates: [URL?] = [
            appSupport?
                .appendingPathComponent("Voxtype", isDirectory: true)
                .appendingPathComponent("Models", isDirectory: true)
                .appendingPathComponent(modelFolderName, isDirectory: true),
            Bundle.main.resourceURL?.appendingPathComponent("model", isDirectory: true)
        ]

        for candidate in candidates.compactMap({ $0 }) {
            let valid = requiredFiles.allSatisfy { fileName in
                let path = candidate.appendingPathComponent(fileName).path
                return fm.fileExists(atPath: path)
            }
            if valid {
                return candidate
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
                          language: String = "auto",
                          completion: @escaping (Result<TimeInterval, Error>) -> Void) {
        lock.lock()
        savedModelDir = modelDir
        savedLanguage = language
        isConfigured = true
        if let existing = stt {
            lock.unlock()
            DispatchQueue.main.async { completion(.success(0)) }
            _ = existing
            return
        }
        let task = getOrStartLoadTaskLocked(modelDir: modelDir)
        lock.unlock()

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
        _ = getOrStartLoadTaskLocked(modelDir: dir)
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
                    completion: @escaping (String?, TimeInterval) -> Void) {
        guard !samples.isEmpty else {
            DispatchQueue.main.async { completion(nil, 0) }
            return
        }

        lock.lock()
        let currentSTT = stt
        let existingTask = loadTask
        let dir = savedModelDir
        let configured = isConfigured
        let langCode = savedLanguage
        let taskToAwait: Task<Qwen3ASRSTT, Error>?
        if currentSTT != nil {
            taskToAwait = nil
        } else if let existingTask {
            taskToAwait = existingTask
        } else if configured, let dir {
            taskToAwait = getOrStartLoadTaskLocked(modelDir: dir)
        } else {
            taskToAwait = nil
        }
        lock.unlock()

        guard currentSTT != nil || taskToAwait != nil else {
            DispatchQueue.main.async { completion(nil, 0) }
            return
        }

        let mappedLang = Self.mapQwenLanguage(langCode)
        let hotwordContext = DictionaryStore.shared.buildHotwordContext()

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(nil, 0) }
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
                    DispatchQueue.main.async { completion(nil, 0) }
                    return
                }
            } else {
                DispatchQueue.main.async { completion(nil, 0) }
                return
            }

            let start = Date()
            let normalized = Self.applyLightweightAGC(samples)
            let chunks = Self.splitOnSilence(normalized, sampleRate: sampleRate)
            let padCount = Int(Double(sampleRate) * 0.2) // 200ms leading & trailing silence padding
            let silencePad = [Float](repeating: 0.0, count: padCount)

            var segments: [String] = []
            for chunk in chunks {
                guard Self.hasLikelySpeech(chunk, sampleRate: sampleRate) else { continue }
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
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        segments.append(text)
                    }
                } catch {
                    VoxtypeLogger.shared.log("Qwen3-ASR transcribe error: \(error.localizedDescription)")
                }
            }

            let elapsed = Date().timeIntervalSince(start)
            let combined = Self.joinSegments(segments)
            _ = self

            DispatchQueue.main.async {
                completion(combined.isEmpty ? nil : combined, elapsed)
            }
        }
    }

    // MARK: - Private Loading

    private func getOrStartLoadTaskLocked(modelDir: URL) -> Task<Qwen3ASRSTT, Error> {
        if let existing = loadTask {
            return existing
        }
        let start = Date()
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> Qwen3ASRSTT in
            let loaded = try await Qwen3ASRSTT.loadWithWarmup(from: modelDir)
            try Task.checkCancellation()
            let elapsed = Date().timeIntervalSince(start)
            VoxtypeLogger.shared.log("Qwen3-ASR-1.7B-4bit loaded & warmed up in \(Int(elapsed * 1000))ms")
            if let self {
                self.lock.lock()
                self.stt = loaded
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

    /// Checks whether audio likely contains human speech rather than silence, hiss, or a single tap/click.
    static func hasLikelySpeech(_ samples: [Float], sampleRate: Int = 16000) -> Bool {
        guard samples.count >= 1600 else { return false }

        var peak: Float = 0
        var totalSumSq: Double = 0
        let frameSize = max(1, sampleRate / 20) // 50ms frame
        var activeFrames = 0
        var idx = 0

        while idx < samples.count {
            let end = min(samples.count, idx + frameSize)
            var frameSumSq: Double = 0
            for i in idx..<end {
                let s = samples[i]
                let a = abs(s)
                if a > peak { peak = a }
                let d = Double(s)
                frameSumSq += d * d
            }
            totalSumSq += frameSumSq
            let frameRMS = sqrt(frameSumSq / Double(end - idx))
            if frameRMS >= 0.008 {
                activeFrames += 1
            }
            idx = end
        }

        let overallRMS = sqrt(totalSumSq / Double(samples.count))
        guard peak >= 0.015 else { return false }
        return overallRMS >= 0.003 || activeFrames >= 2
    }

    /// Boosts quiet recordings so soft English unvoiced consonants (/θ/, /s/, /k/, /t/) remain clear.
    private static func applyLightweightAGC(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return samples }
        var peak: Float = 0
        var sumSq: Double = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
            let d = Double(s)
            sumSq += d * d
        }
        let rms = sqrt(sumSq / Double(samples.count))
        // Never amplify pure background hiss / silence
        guard peak >= 0.015 && peak < 0.28 && rms >= 0.003 else {
            return samples
        }
        let gain = min(Float(6.0), Float(0.42) / peak)
        var out = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let v = samples[i] * gain
            out[i] = max(-0.98, min(0.98, v))
        }
        return out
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
