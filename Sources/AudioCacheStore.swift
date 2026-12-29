import Foundation

struct FlaggedSampleMetadata: Codable {
    let id: String
    let timestamp: Date
    let reason: String
    let originalText: String?
    let rawText: String?
    let correctedText: String?
    let durationSec: Double
    let peakDb: Float?
    let rmsDb: Float?
    let noiseFloorDb: Float?
    let agcGainDb: Float?
    let frontmostApp: String?
    let modelVariant: String?
    let dropReason: String?
    let rerecordDelaySec: Double?
}

/// Pure-local FIFO audio ring buffer storing recent 16kHz mono 16-bit PCM WAV files
/// plus a capped `flagged/` subfolder for user-corrected samples and dropped-then-rerecorded clips.
final class AudioCacheStore {
    static let shared = AudioCacheStore()

    let baseDir: URL
    let flaggedDir: URL
    private let maxRecentFiles: Int
    private let maxRecentBytes: UInt64
    private let maxFlaggedBytes: UInt64
    private let queue = DispatchQueue(label: "com.amos.voxtype.audiocache", qos: .utility)

    private var lastDroppedClip: (samples: [Float], sampleRate: Int, timestamp: Date, metrics: AudioMetrics, dropReason: String, frontmostApp: String?, modelVariant: String)?
    private let stateLock = NSLock()

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.baseDir = appSupport
            .appendingPathComponent("Voxtype", isDirectory: true)
            .appendingPathComponent("AudioCache", isDirectory: true)
        self.flaggedDir = baseDir.appendingPathComponent("flagged", isDirectory: true)
        self.maxRecentFiles = 200
        self.maxRecentBytes = 200 * 1024 * 1024
        self.maxFlaggedBytes = 50 * 1024 * 1024
        ensureDirectories()
        queue.async { [weak self] in
            self?.pruneRecentLocked()
            self?.pruneFlaggedLocked()
        }
    }

    /// Isolated initializer for unit tests.
    init(baseDir: URL,
         maxRecentFiles: Int = 200,
         maxRecentBytes: UInt64 = 200 * 1024 * 1024,
         maxFlaggedBytes: UInt64 = 50 * 1024 * 1024) {
        self.baseDir = baseDir
        self.flaggedDir = baseDir.appendingPathComponent("flagged", isDirectory: true)
        self.maxRecentFiles = maxRecentFiles
        self.maxRecentBytes = maxRecentBytes
        self.maxFlaggedBytes = maxFlaggedBytes
        ensureDirectories()
    }

    func recentWavURL(for id: UUID) -> URL {
        baseDir.appendingPathComponent("\(id.uuidString).wav")
    }

    func hasCachedAudio(for id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: recentWavURL(for: id).path)
            || FileManager.default.fileExists(atPath: flaggedDir.appendingPathComponent("\(id.uuidString).wav").path)
    }

    /// Stores a transcribed recording asynchronously into the FIFO ring buffer.
    func store(id: UUID, samples: [Float], sampleRate: Int = 16000) {
        guard !samples.isEmpty else { return }
        let url = recentWavURL(for: id)
        queue.async { [weak self] in
            guard let self else { return }
            self.ensureDirectories()
            if let data = Self.encodeWavPCM16(samples: samples, sampleRate: sampleRate) {
                try? data.write(to: url, options: .atomic)
                self.pruneRecentLocked()
            }
        }
    }

    /// Synchronous helper for deterministic tests.
    func storeSync(id: UUID, samples: [Float], sampleRate: Int = 16000) {
        guard !samples.isEmpty else { return }
        ensureDirectories()
        if let data = Self.encodeWavPCM16(samples: samples, sampleRate: sampleRate) {
            try? data.write(to: recentWavURL(for: id), options: .atomic)
            pruneRecentLocked()
        }
    }

    /// Remembers a gate-dropped clip in memory so if the user immediately re-records within 10s,
    /// the dropped clip can be archived locally into `AudioCache/flagged/`.
    func recordDroppedClip(samples: [Float],
                           sampleRate: Int = 16000,
                           metrics: AudioMetrics,
                           dropReason: String,
                           frontmostApp: String?,
                           modelVariant: String = "qwen3-1.7b-4bit") {
        stateLock.lock()
        lastDroppedClip = (samples, sampleRate, Date(), metrics, dropReason, frontmostApp, modelVariant)
        stateLock.unlock()
    }

    /// Checks whether a recording start occurred within 10 seconds of the previous gate-dropped clip;
    /// if so, archives that dropped clip locally into `AudioCache/flagged/` (subject to the 50 MB cap).
    func handleRecordingStarted(now: Date = Date()) {
        stateLock.lock()
        let pending = lastDroppedClip
        lastDroppedClip = nil
        stateLock.unlock()

        guard let clip = pending else { return }
        let delay = now.timeIntervalSince(clip.timestamp)
        guard delay >= 0 && delay <= 10.0 else { return }

        let stamp = Int64(clip.timestamp.timeIntervalSince1970 * 1000)
        let baseName = "dropped-\(stamp)"
        queue.async { [weak self] in
            guard let self else { return }
            self.archiveDroppedClip(
                baseName: baseName,
                samples: clip.samples,
                sampleRate: clip.sampleRate,
                timestamp: clip.timestamp,
                metrics: clip.metrics,
                dropReason: clip.dropReason,
                frontmostApp: clip.frontmostApp,
                modelVariant: clip.modelVariant,
                rerecordDelaySec: delay
            )
        }
    }

    /// Archives a user-corrected history entry (and its cached WAV if still present) into `AudioCache/flagged/`.
    func flagCorrectedEntry(_ entry: TranscriptEntry, correctedText: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ensureDirectories()
            let srcWav = self.recentWavURL(for: entry.id)
            let dstWav = self.flaggedDir.appendingPathComponent("\(entry.id.uuidString).wav")
            let fm = FileManager.default
            if fm.fileExists(atPath: srcWav.path) {
                try? fm.removeItem(at: dstWav)
                try? fm.copyItem(at: srcWav, to: dstWav)
            }

            let meta = FlaggedSampleMetadata(
                id: entry.id.uuidString,
                timestamp: entry.timestamp,
                reason: "user_correction",
                originalText: entry.text,
                rawText: entry.rawText,
                correctedText: correctedText,
                durationSec: entry.durationSec,
                peakDb: entry.peakDb,
                rmsDb: entry.rmsDb,
                noiseFloorDb: entry.noiseFloorDb,
                agcGainDb: entry.agcGainDb,
                frontmostApp: entry.frontmostApp,
                modelVariant: entry.modelVariant,
                dropReason: nil,
                rerecordDelaySec: nil
            )
            let metaURL = self.flaggedDir.appendingPathComponent("\(entry.id.uuidString).json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(meta) {
                try? data.write(to: metaURL, options: .atomic)
            }
            self.pruneFlaggedLocked()
        }
    }

    func pruneRecentSync() {
        pruneRecentLocked()
    }

    /// Encodes mono Float32 samples [-1, 1] into a compact 16-bit PCM RIFF/WAVE payload.
    static func encodeWavPCM16(samples: [Float], sampleRate: Int = 16000) -> Data? {
        guard !samples.isEmpty, sampleRate > 0 else { return nil }
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)
        let riffSize = UInt32(36) + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append(contentsOf: "RIFF".utf8)
        data.appendLE(riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1)) // PCM
        data.appendLE(numChannels)
        data.appendLE(UInt32(sampleRate))
        data.appendLE(byteRate)
        data.appendLE(blockAlign)
        data.appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.appendLE(dataSize)

        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            let pcm = Int16((clamped * 32767.0).rounded())
            data.appendLE(pcm)
        }
        return data
    }

    private func archiveDroppedClip(baseName: String,
                                    samples: [Float],
                                    sampleRate: Int,
                                    timestamp: Date,
                                    metrics: AudioMetrics,
                                    dropReason: String,
                                    frontmostApp: String?,
                                    modelVariant: String,
                                    rerecordDelaySec: Double) {
        ensureDirectories()
        if let wavData = Self.encodeWavPCM16(samples: samples, sampleRate: sampleRate) {
            let wavURL = flaggedDir.appendingPathComponent("\(baseName).wav")
            try? wavData.write(to: wavURL, options: .atomic)
        }
        let meta = FlaggedSampleMetadata(
            id: baseName,
            timestamp: timestamp,
            reason: "dropped_rerecord_10s",
            originalText: nil,
            rawText: nil,
            correctedText: nil,
            durationSec: metrics.durationSec,
            peakDb: metrics.peakDb,
            rmsDb: metrics.rmsDb,
            noiseFloorDb: metrics.noiseFloorDb,
            agcGainDb: metrics.agcGainDb,
            frontmostApp: frontmostApp,
            modelVariant: modelVariant,
            dropReason: dropReason,
            rerecordDelaySec: rerecordDelaySec
        )
        let metaURL = flaggedDir.appendingPathComponent("\(baseName).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(meta) {
            try? data.write(to: metaURL, options: .atomic)
        }
        pruneFlaggedLocked()
        VoxtypeLogger.shared.log("Archived dropped-then-rerecorded clip: \(baseName) (delay=\(String(format: "%.2f", rerecordDelaySec))s, reason=\(dropReason))")
    }

    private func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: flaggedDir, withIntermediateDirectories: true)
    }

    private func pruneRecentLocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: baseDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var files: [(url: URL, size: UInt64, mtime: Date)] = []
        var totalSize: UInt64 = 0
        for url in urls where url.pathExtension.lowercased() == "wav" {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else { continue }
            let size = UInt64(vals.fileSize ?? 0)
            let mtime = vals.contentModificationDate ?? .distantPast
            files.append((url, size, mtime))
            totalSize += size
        }

        // Oldest first (FIFO eviction)
        files.sort { $0.mtime < $1.mtime }

        var remainingCount = files.count
        var idx = 0
        while idx < files.count && (remainingCount > maxRecentFiles || totalSize > maxRecentBytes) {
            let victim = files[idx]
            try? fm.removeItem(at: victim.url)
            totalSize = totalSize >= victim.size ? (totalSize - victim.size) : 0
            remainingCount -= 1
            idx += 1
        }
    }

    private func pruneFlaggedLocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: flaggedDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var files: [(url: URL, size: UInt64, mtime: Date)] = []
        var totalSize: UInt64 = 0
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else { continue }
            let size = UInt64(vals.fileSize ?? 0)
            let mtime = vals.contentModificationDate ?? .distantPast
            files.append((url, size, mtime))
            totalSize += size
        }

        files.sort { $0.mtime < $1.mtime }
        var idx = 0
        while idx < files.count && totalSize > maxFlaggedBytes {
            let victim = files[idx]
            try? fm.removeItem(at: victim.url)
            totalSize = totalSize >= victim.size ? (totalSize - victim.size) : 0
            idx += 1
        }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { buf in
            append(buf.bindMemory(to: UInt8.self))
        }
    }
}
