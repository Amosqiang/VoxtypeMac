import AVFoundation
import CoreMedia
import Foundation

final class AudioRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private var captureSession: AVCaptureSession?
    private let captureQueue = DispatchQueue(label: "com.amos.voxtype.audio.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var samples: [Float] = []
    private var isRecording = false
    private var startTime: Date?
    private var smoothedLevel: Float = 0.0

    var onAudioLevel: ((Float) -> Void)?

    static let targetSampleRate: Double = 16000.0
    private static let maxSamples: Int = Int(targetSampleRate * 600.0)

    static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestPermission(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }

    func start(preferredDeviceUID: String? = nil) throws {
        if isRecording { return }

        lock.lock()
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(Int(Self.targetSampleRate * 15))
        smoothedLevel = 0.0
        lock.unlock()

        guard let device = AudioDeviceManager.captureDevice(forUID: preferredDeviceUID) else {
            throw NSError(domain: "VoxtypeAudio", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "未检测到可用麦克风输入设备"
            ])
        }

        let session = AVCaptureSession()
        session.beginConfiguration()

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            session.commitConfiguration()
            VoxtypeLogger.shared.log("AVCaptureDeviceInput failed for \(device.localizedName): \(error.localizedDescription)")
            // If specific mic failed (e.g. disconnected external/iPhone mic), fallback to default mic
            if let uid = preferredDeviceUID, !uid.isEmpty,
               let fallbackDev = AVCaptureDevice.default(for: .audio),
               fallbackDev.uniqueID != device.uniqueID {
                VoxtypeLogger.shared.log("Falling back to system default mic: \(fallbackDev.localizedName)")
                try start(preferredDeviceUID: nil)
                return
            }
            throw error
        }

        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw NSError(domain: "VoxtypeAudio", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "无法连接麦克风：\(device.localizedName)"
            ])
        }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(self, queue: captureQueue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw NSError(domain: "VoxtypeAudio", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "无法初始化音频输出流"
            ])
        }
        session.addOutput(output)
        session.commitConfiguration()

        VoxtypeLogger.shared.log("Starting AVCaptureSession on mic: \(device.localizedName)")
        session.startRunning()

        guard session.isRunning else {
            throw NSError(domain: "VoxtypeAudio", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "麦克风启动失败：\(device.localizedName)"
            ])
        }

        self.captureSession = session
        self.isRecording = true
        self.startTime = Date()
    }

    func stop() -> (samples: [Float], duration: TimeInterval) {
        guard isRecording else { return ([], 0) }
        isRecording = false

        if let session = captureSession {
            session.stopRunning()
            captureSession = nil
        }

        let duration = startTime.map { Date().timeIntervalSince($0) } ?? 0
        startTime = nil

        lock.lock()
        let captured = samples
        samples.removeAll(keepingCapacity: false)
        smoothedLevel = 0.0
        lock.unlock()

        return (captured, duration)
    }

    // MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let byteLength = CMBlockBufferGetDataLength(blockBuffer)
        let floatCount = byteLength / MemoryLayout<Float>.size
        guard floatCount > 0 else { return }

        var chunk = [Float](repeating: 0, count: floatCount)
        let status = chunk.withUnsafeMutableBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: byteLength, destination: base)
        }
        guard status == kCMBlockBufferNoErr else { return }

        var sumSquares: Float = 0
        for i in 0..<floatCount {
            let v = chunk[i]
            sumSquares += v * v
        }

        let rms = sqrt(sumSquares / Float(floatCount))
        let db = 20.0 * log10(max(rms, 1e-5))
        let rawLevel = min(1.0, max(0.0, (db + 54.0) / 40.0))
        let curved = pow(rawLevel, 1.35)

        lock.lock()
        let alpha: Float = curved > smoothedLevel ? 0.65 : 0.28
        smoothedLevel = smoothedLevel * (1.0 - alpha) + curved * alpha
        let emitted = smoothedLevel
        if samples.count + chunk.count <= Self.maxSamples {
            samples.append(contentsOf: chunk)
        }
        lock.unlock()

        if let callback = onAudioLevel {
            DispatchQueue.main.async {
                callback(emitted)
            }
        }
    }
}
