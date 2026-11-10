import Accelerate
import Foundation

public struct TempoEstimate: Sendable, Hashable, Codable {
    public var bpm: Double
    /// Time (seconds) of one beat; all beats are `beatOffset + k · 60/bpm`.
    public var beatOffset: Double
    /// Rough reliability, ≥ 0 (comb score relative to the envelope mean; ~1 = no periodicity).
    public var confidence: Double
}

/// Constant-tempo estimation: autocorrelation comb over the onset envelope with a log-normal tempo
/// prior, then a fine period + phase search that aligns a beat comb with the onsets.
public enum TempoEstimator {
    public static func estimate(
        _ envelope: OnsetEnvelope,
        range: ClosedRange<Double> = 60...200,
        preferredBPM: Double = 115
    ) -> TempoEstimate? {
        let fr = envelope.frameRate
        let x = envelope.values
        guard x.count > Int(fr * 4) else { return nil }

        // Mean-removed autocorrelation up to 4 beats of the slowest tempo.
        let mean = vDSP.mean(x)
        let centred = vDSP.add(-mean, x)
        let maxLag = min(x.count - 1, Int(4 * 60 / range.lowerBound * fr) + 2)
        var acf = [Float](repeating: 0, count: maxLag + 1)
        centred.withUnsafeBufferPointer { p in
            for lag in 1...maxLag {
                var sum: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &sum, vDSP_Length(x.count - lag))
                acf[lag] = sum / Float(x.count - lag)
            }
        }
        func acfAt(_ lag: Double) -> Double {
            let i = Int(lag)
            guard i >= 1, i + 1 <= maxLag else { return 0 }
            let f = lag - Double(i)
            return Double(acf[i]) * (1 - f) + Double(acf[i + 1]) * f
        }

        // Coarse: comb-filtered ACF × tempo prior.
        var best = (bpm: range.lowerBound, score: -Double.infinity)
        var bpm = range.lowerBound
        while bpm <= range.upperBound {
            let period = 60 / bpm * fr
            var score = 0.0
            for m in 1...4 { score += acfAt(period * Double(m)) / Double(m) }
            let prior = exp(-0.5 * pow(log2(bpm / preferredBPM) / 0.9, 2))
            score *= prior
            if score > best.score { best = (bpm, score) }
            bpm += 0.5
        }

        // Fine: period + phase search of a beat comb on the raw envelope (±1.5 BPM, 0.02 BPM steps).
        var fine = (bpm: best.bpm, phase: 0.0, score: -Double.infinity)
        var candidate = max(range.lowerBound, best.bpm - 1.5)
        let upper = min(range.upperBound, best.bpm + 1.5)
        while candidate <= upper {
            let period = 60 / candidate * fr
            var phase = 0.0
            while phase < period {
                var sum = 0.0
                var count = 0
                var position = phase
                while position < Double(x.count - 1) {
                    let i = Int(position)
                    let f = Float(position - Double(i))
                    sum += Double(x[i] * (1 - f) + x[i + 1] * f)
                    count += 1
                    position += period
                }
                let score = count > 0 ? sum / Double(count) : 0
                if score > fine.score { fine = (candidate, phase, score) }
                phase += 1
            }
            candidate += 0.02
        }

        var finalBPM = fine.bpm
        if abs(finalBPM - finalBPM.rounded()) < 0.15 { finalBPM = finalBPM.rounded() }
        return TempoEstimate(
            bpm: finalBPM,
            beatOffset: fine.phase / fr,
            confidence: fine.score / max(Double(mean), 1e-6)
        )
    }
}
