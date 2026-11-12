import Accelerate
import Foundation

/// Global tuning of a recording relative to A = 440 Hz, from strong spectral peaks.
///
/// Long-window FFT frames, parabolic interpolation of local maxima in 40–330 Hz, each peak's
/// deviation from the nearest equal-tempered pitch in cents, then a magnitude-weighted circular mean
/// (so −49 and +49 cents average to ±50, not 0).
public enum TuningEstimator {
    public struct Estimate: Sendable {
        /// Offset from A440 equal temperament in cents (−50 ..< 50).
        public var cents: Double
        /// 0…1 concentration of the peak deviations (1 = all agree).
        public var consistency: Double
        public var referenceA: Double { 440 * pow(2, cents / 1200) }
    }

    public static func estimate(_ signal: [Float], sampleRate: Double) -> Estimate? {
        let size = 2048
        let hop = Int(0.25 * sampleRate)
        guard signal.count > size, hop > 0,
              let dft = try? vDSP.DiscreteFourierTransform(count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        else { return nil }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        let zeros = [Float](repeating: 0, count: size)
        var real = zeros, imag = zeros
        let lo = max(2, Int(40 / sampleRate * Double(size))), hi = min(size / 2 - 2, Int(330 / sampleRate * Double(size)))
        guard hi > lo else { return nil }

        var sumX = 0.0, sumY = 0.0, total = 0.0
        var start = 0
        while start + size <= signal.count {
            let frame = vDSP.multiply(signal[start..<(start + size)], window)
            dft.transform(inputReal: frame, inputImaginary: zeros, outputReal: &real, outputImaginary: &imag)
            var magnitude = [Double](repeating: 0, count: hi + 2)
            for k in (lo - 1)...(hi + 1) { magnitude[k] = Double(hypotf(real[k], imag[k])) }
            let peak = magnitude[lo...hi].max() ?? 0
            if peak > 0 {
                for k in lo...hi where magnitude[k] > magnitude[k - 1] && magnitude[k] >= magnitude[k + 1] && magnitude[k] > 0.3 * peak {
                    // Parabolic interpolation on log magnitude.
                    let a = log(magnitude[k - 1] + 1e-12), b = log(magnitude[k] + 1e-12), c = log(magnitude[k + 1] + 1e-12)
                    let denominator = a - 2 * b + c
                    let offset = denominator != 0 ? 0.5 * (a - c) / denominator : 0
                    let frequency = (Double(k) + max(-0.5, min(0.5, offset))) * sampleRate / Double(size)
                    let midi = Pitch.midi(frequency: frequency)
                    let angle = 2 * Double.pi * (midi - midi.rounded())
                    let weight = magnitude[k]
                    sumX += weight * cos(angle)
                    sumY += weight * sin(angle)
                    total += weight
                }
            }
            start += hop
        }
        guard total > 0 else { return nil }
        let cents = atan2(sumY, sumX) / (2 * Double.pi) * 100
        return Estimate(cents: cents, consistency: hypot(sumX, sumY) / total)
    }
}
