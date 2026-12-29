import Foundation

struct AudioMetrics: Equatable {
    let durationSec: Double
    let peakLinear: Float
    let peakDb: Float
    let rmsDb: Float
    let noiseFloorDb: Float
    let p90Db: Float
    let snrDb: Float
    let agcGainDb: Float
    let activeFrames50ms: Int
}

struct SpeechGateResult: Equatable {
    let passed: Bool
    let dropReason: String?
    let metrics: AudioMetrics
}

enum AudioProcessor {
    static let targetSpeechRMS: Double = 0.10        // ~ -20 dBFS
    static let maxLinearGain: Double = 5.6           // ~ +15.0 dB
    static let limiterKnee: Double = 0.70            // soft-knee tanh threshold
    static let limiterCeiling: Double = 0.98         // asymptotic ceiling
    static let highPassCutoffHz: Double = 80.0       // remove DC offset, hum, desk thumps

    /// Applies a stable 2nd-order Butterworth high-pass biquad filter (fc = 80 Hz)
    /// to eliminate DC offset, AC hum, and low-frequency desk/key vibration before energy analysis.
    static func highPassFilter(_ samples: [Float], sampleRate: Int = 16000, cutoffHz: Double = highPassCutoffHz) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return samples }
        let fs = Double(sampleRate)
        let fc = min(max(cutoffHz, 1.0), fs * 0.45)
        let w0 = 2.0 * Double.pi * fc / fs
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let q = 1.0 / sqrt(2.0) // Butterworth
        let alpha = sinw0 / (2.0 * q)

        let a0 = 1.0 + alpha
        let b0 = ((1.0 + cosw0) * 0.5) / a0
        let b1 = (-(1.0 + cosw0)) / a0
        let b2 = ((1.0 + cosw0) * 0.5) / a0
        let a1 = (-2.0 * cosw0) / a0
        let a2 = (1.0 - alpha) / a0

        var z1 = 0.0
        var z2 = 0.0
        var out = [Float](repeating: 0, count: samples.count)
        out.reserveCapacity(samples.count)

        for i in 0..<samples.count {
            let x = Double(samples[i])
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            out[i] = Float(y)
        }
        return out
    }

    /// Computes acoustic metrics using 20ms frames for P10/P90 loudness and 50ms frames for speech activity.
    static func analyze(_ samples: [Float], sampleRate: Int = 16000, agcGainDb: Float = 0) -> AudioMetrics {
        guard !samples.isEmpty, sampleRate > 0 else {
            return AudioMetrics(
                durationSec: 0,
                peakLinear: 0,
                peakDb: -100,
                rmsDb: -100,
                noiseFloorDb: -100,
                p90Db: -100,
                snrDb: 0,
                agcGainDb: agcGainDb,
                activeFrames50ms: 0
            )
        }

        let durationSec = Double(samples.count) / Double(sampleRate)
        var peak: Float = 0
        var totalSumSq: Double = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
            let d = Double(s)
            totalSumSq += d * d
        }
        let overallRms = sqrt(totalSumSq / Double(samples.count))

        // 20ms frame RMS distribution for P10 (noise floor) and P90 (speech loudness)
        let frame20 = max(1, sampleRate / 50)
        var rms20: [Double] = []
        rms20.reserveCapacity((samples.count + frame20 - 1) / frame20)
        var idx = 0
        while idx < samples.count {
            let end = min(samples.count, idx + frame20)
            var sumSq = 0.0
            for i in idx..<end {
                let d = Double(samples[i])
                sumSq += d * d
            }
            rms20.append(sqrt(sumSq / Double(end - idx)))
            idx = end
        }
        rms20.sort()
        let p10Rms = percentile(rms20, p: 0.10)
        let p90Rms = percentile(rms20, p: 0.90)
        let noiseFloorDb = toDb(p10Rms)
        let p90Db = toDb(p90Rms)
        let snrDb = max(0, p90Db - noiseFloorDb)

        // Count 50ms frames that rise at least +8 dB above the noise floor (with a tiny absolute floor)
        let frame50 = max(1, sampleRate / 20)
        let activeThreshold = max(0.002, p10Rms * pow(10.0, 8.0 / 20.0))
        var activeFrames50 = 0
        idx = 0
        while idx < samples.count {
            let end = min(samples.count, idx + frame50)
            var sumSq = 0.0
            for i in idx..<end {
                let d = Double(samples[i])
                sumSq += d * d
            }
            let frameRms = sqrt(sumSq / Double(end - idx))
            if frameRms >= activeThreshold {
                activeFrames50 += 1
            }
            idx = end
        }

        return AudioMetrics(
            durationSec: durationSec,
            peakLinear: peak,
            peakDb: toDb(Double(peak)),
            rmsDb: toDb(overallRms),
            noiseFloorDb: noiseFloorDb,
            p90Db: p90Db,
            snrDb: snrDb,
            agcGainDb: agcGainDb,
            activeFrames50ms: activeFrames50
        )
    }

    /// Evaluates whether the raw recording likely contains speech after 80 Hz high-pass filtering.
    /// Intentionally permissive for quiet/whispered voices while still blocking absolute digital silence.
    static func evaluateSpeechGate(_ rawSamples: [Float], sampleRate: Int = 16000) -> SpeechGateResult {
        let filtered = highPassFilter(rawSamples, sampleRate: sampleRate)
        let metrics = analyze(filtered, sampleRate: sampleRate)

        guard rawSamples.count >= 1600 else {
            return SpeechGateResult(passed: false, dropReason: "too_few_samples(\(rawSamples.count))", metrics: metrics)
        }

        // Reject pure digital silence or ultra-faint floor noise
        if metrics.peakLinear < 0.002 {
            return SpeechGateResult(passed: false, dropReason: "digital_silence", metrics: metrics)
        }

        // Pass if peak >= -42 dBFS (0.008) OR at least 2 x 50ms frames exceed noise floor by >= 8 dB
        let peakPass = metrics.peakLinear >= 0.008
        let dynamicPass = metrics.activeFrames50ms >= 2
        if peakPass || dynamicPass {
            return SpeechGateResult(passed: true, dropReason: nil, metrics: metrics)
        }

        return SpeechGateResult(passed: false, dropReason: "below_speech_threshold", metrics: metrics)
    }

    /// Full front-end preprocessing:
    /// 1. 80 Hz Butterworth high-pass filter (removes DC offset & low-frequency rumble/thumps)
    /// 2. P90 frame-RMS loudness-driven AGC (immune to isolated keyboard spikes!)
    ///    - Targets -20 dBFS (RMS 0.10) with up to +15 dB (5.6x) gain
    ///    - Noise-floor protection: full boost only when P90 - P10 >= 6 dB
    /// 3. Smooth soft-knee tanh limiter starting at 0.70 (asymptotic ceiling 0.98)
    static func preprocessForASR(_ rawSamples: [Float], sampleRate: Int = 16000) -> (samples: [Float], metrics: AudioMetrics) {
        guard !rawSamples.isEmpty else {
            return ([], analyze([], sampleRate: sampleRate))
        }

        let filtered = highPassFilter(rawSamples, sampleRate: sampleRate)
        let preMetrics = analyze(filtered, sampleRate: sampleRate)

        let p90Rms = pow(10.0, Double(preMetrics.p90Db) / 20.0)
        var appliedGain: Double = 1.0

        // Never amplify digital silence or ultra-quiet static
        if p90Rms >= 1e-4 && preMetrics.peakLinear >= 0.002 && p90Rms < targetSpeechRMS {
            let desiredGain = min(maxLinearGain, targetSpeechRMS / p90Rms)
            if preMetrics.snrDb >= 6.0 {
                appliedGain = desiredGain
            } else {
                // Smoothly taper gain down toward 1.0 when signal-to-noise gap is below 6 dB
                let snrRatio = max(0.0, Double(preMetrics.snrDb) / 6.0)
                appliedGain = 1.0 + (desiredGain - 1.0) * snrRatio
            }
        }

        var processed = [Float](repeating: 0, count: filtered.count)
        let span = limiterCeiling - limiterKnee
        for i in 0..<filtered.count {
            let boosted = Double(filtered[i]) * appliedGain
            processed[i] = Float(softLimit(boosted, knee: limiterKnee, span: span))
        }

        let gainDb = Float(20.0 * log10(max(appliedGain, 1e-5)))
        let finalMetrics = AudioMetrics(
            durationSec: preMetrics.durationSec,
            peakLinear: preMetrics.peakLinear,
            peakDb: preMetrics.peakDb,
            rmsDb: preMetrics.rmsDb,
            noiseFloorDb: preMetrics.noiseFloorDb,
            p90Db: preMetrics.p90Db,
            snrDb: preMetrics.snrDb,
            agcGainDb: gainDb,
            activeFrames50ms: preMetrics.activeFrames50ms
        )
        return (processed, finalMetrics)
    }

    /// C1-continuous soft-knee tanh limiter: linear for |x| <= knee, smoothly saturates toward ceiling.
    static func softLimit(_ x: Double, knee: Double = limiterKnee, span: Double = limiterCeiling - limiterKnee) -> Double {
        let absX = abs(x)
        guard absX > knee else { return x }
        let sign: Double = x < 0 ? -1.0 : 1.0
        return sign * (knee + span * tanh((absX - knee) / span))
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let clamped = max(0.0, min(1.0, p))
        let pos = clamped * Double(sorted.count - 1)
        let low = Int(floor(pos))
        let high = Int(ceil(pos))
        if low == high { return sorted[low] }
        let frac = pos - Double(low)
        return sorted[low] * (1.0 - frac) + sorted[high] * frac
    }

    static func toDb(_ linear: Double) -> Float {
        Float(20.0 * log10(max(linear, 1e-5)))
    }
}
