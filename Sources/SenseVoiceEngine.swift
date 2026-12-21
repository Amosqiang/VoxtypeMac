import Foundation

final class SenseVoiceEngine {
    private let queue = DispatchQueue(label: "com.amos.voxtype.asr", qos: .userInitiated)
    private var handle: OpaquePointer?
    private var savedModelPath: String = ""
    private var savedTokensPath: String = ""
    private var savedLanguage: String = "zh"
    private var savedThreads: Int32 = 4

    private(set) var isLoaded: Bool = false
    private(set) var isConfigured: Bool = false

    func configureAndLoad(modelPath: String,
                          tokensPath: String,
                          language: String = "zh",
                          threads: Int32 = 4,
                          completion: @escaping (Result<TimeInterval, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.savedModelPath = modelPath
            self.savedTokensPath = tokensPath
            self.savedLanguage = language
            self.savedThreads = threads
            self.isConfigured = true
            self.loadLocked(completion: completion)
        }
    }

    /// Pre-warms the model in the background (e.g. the instant user presses Option to speak!)
    /// so by the time they finish speaking (~1-5s), the 450ms reload is already complete.
    func ensureLoadedInBackground() {
        queue.async { [weak self] in
            guard let self = self, self.isConfigured, !self.isLoaded else { return }
            self.loadLocked(completion: nil)
        }
    }

    /// Frees the ONNX Runtime session & ~830 MB RAM when idle.
    func unload(completion: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if let existing = self.handle {
                vt_recognizer_destroy(existing)
                self.handle = nil
                self.isLoaded = false
                VoxtypeLogger.shared.log("SenseVoice unloaded to save RAM")
            }
            if let cb = completion {
                DispatchQueue.main.async { cb() }
            }
        }
    }

    func transcribe(samples: [Float],
                    sampleRate: Int32 = 16000,
                    completion: @escaping (String?, TimeInterval) -> Void) {
        queue.async { [weak self] in
            guard let self = self, !samples.isEmpty else {
                DispatchQueue.main.async { completion(nil, 0) }
                return
            }

            // If unloaded while idle, seamlessly reload right before decoding
            if self.handle == nil && self.isConfigured {
                self.loadLocked(completion: nil)
            }
            guard let rec = self.handle else {
                DispatchQueue.main.async { completion(nil, 0) }
                return
            }

            let start = Date()
            let chunkLimit = Int(sampleRate) * 28
            var segments: [String] = []
            var offset = 0

            while offset < samples.count {
                let end = min(samples.count, offset + chunkLimit)
                let slice = Array(samples[offset..<end])
                let cText: UnsafeMutablePointer<CChar>? = slice.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return nil }
                    return vt_recognizer_transcribe(rec, base, Int32(buf.count), sampleRate)
                }
                if let ptr = cText {
                    let s = String(cString: ptr).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty {
                        segments.append(s)
                    }
                    vt_recognizer_free_string(ptr)
                }
                offset = end
            }

            let elapsed = Date().timeIntervalSince(start)
            let combined = segments.isEmpty ? nil : segments.joined()

            DispatchQueue.main.async {
                completion(combined, elapsed)
            }
        }
    }

    private func loadLocked(completion: ((Result<TimeInterval, Error>) -> Void)?) {
        let start = Date()

        if let existing = self.handle {
            vt_recognizer_destroy(existing)
            self.handle = nil
            self.isLoaded = false
        }

        let created = savedModelPath.withCString { mPtr in
            savedTokensPath.withCString { tPtr in
                savedLanguage.withCString { lPtr in
                    vt_recognizer_create(mPtr, tPtr, lPtr, savedThreads, 1)
                }
            }
        }

        let elapsed = Date().timeIntervalSince(start)
        if let rec = created {
            self.handle = rec
            self.isLoaded = true
            VoxtypeLogger.shared.log("SenseVoice loaded (\(savedLanguage)) in \(Int(elapsed * 1000))ms")
            if let cb = completion {
                DispatchQueue.main.async { cb(.success(elapsed)) }
            }
        } else {
            VoxtypeLogger.shared.log("SenseVoice failed to load")
            let err = NSError(domain: "VoxtypeASR", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "SenseVoice 模型加载失败，请检查模型文件是否完整"
            ])
            if let cb = completion {
                DispatchQueue.main.async { cb(.failure(err)) }
            }
        }
    }

    deinit {
        if let existing = handle {
            vt_recognizer_destroy(existing)
        }
    }
}
