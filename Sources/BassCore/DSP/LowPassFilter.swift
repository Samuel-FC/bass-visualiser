import Accelerate
import Foundation

/// Digital Butterworth low-pass built from cascaded second-order sections (bilinear transform,
/// RBJ biquads with Butterworth Q values). Runs in Double precision for stability at low cutoffs.
public struct ButterworthLowPass {
    public let order: Int
    public let cutoff: Double
    public let sampleRate: Double
    /// Per section: b0, b1, b2, a1, a2 (a0 normalised to 1).
    public let coefficients: [Double]
    private var biquad: vDSP.Biquad<Double>

    public init(order: Int = 8, cutoff: Double, sampleRate: Double) {
        precondition(order >= 2 && order % 2 == 0, "order must be even")
        self.order = order
        self.sampleRate = sampleRate
        self.cutoff = min(max(cutoff, 1), sampleRate * 0.45)

        let w0 = 2 * Double.pi * self.cutoff / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        var coefficients: [Double] = []
        for k in 1...(order / 2) {
            let q = 1 / (2 * sin(Double(2 * k - 1) * .pi / Double(2 * order)))
            let alpha = sinW / (2 * q)
            let a0 = 1 + alpha
            coefficients += [
                (1 - cosW) / 2 / a0,
                (1 - cosW) / a0,
                (1 - cosW) / 2 / a0,
                -2 * cosW / a0,
                (1 - alpha) / a0,
            ]
        }
        self.coefficients = coefficients
        guard let biquad = vDSP.Biquad(
            coefficients: coefficients, channelCount: 1, sectionCount: vDSP_Length(order / 2), ofType: Double.self
        ) else {
            preconditionFailure("vDSP.Biquad setup failed")
        }
        self.biquad = biquad
    }

    /// Linear magnitude response |H(f)|.
    public func magnitude(at frequency: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let z1 = (cos(-w), sin(-w))       // e^{-jw}
        let z2 = (cos(-2 * w), sin(-2 * w)) // e^{-2jw}
        var gain = 1.0
        for section in stride(from: 0, to: coefficients.count, by: 5) {
            let c = coefficients[section..<(section + 5)].map { $0 }
            let num = (c[0] + c[1] * z1.0 + c[2] * z2.0, c[1] * z1.1 + c[2] * z2.1)
            let den = (1 + c[3] * z1.0 + c[4] * z2.0, c[3] * z1.1 + c[4] * z2.1)
            gain *= hypot(num.0, num.1) / hypot(den.0, den.1)
        }
        return gain
    }

    /// Filters a block. State carries over between calls, so a long signal can be streamed in chunks.
    public mutating func process(_ input: [Float]) -> [Float] {
        let doubles = vDSP.floatToDouble(input)
        let output = biquad.apply(input: doubles)
        return vDSP.doubleToFloat(output)
    }
}

/// Isolates the bass register: low-pass at `cutoff` and decimate to a low analysis rate (~2.7–3 kHz).
public enum BassPreprocessor {
    /// Nominal analysis rate; the actual rate is `sampleRate / decimation`.
    public static let targetRate = 2756.25

    public struct Output: Sendable {
        public var samples: [Float]
        public var sampleRate: Double
        /// Rate at which the bass low-pass ran (for computing its response).
        public var filterSampleRate: Double
    }

    public static func extract(_ audio: MonoAudio, cutoff: Double = 350) -> Output {
        var samples = audio.samples
        var rate = audio.sampleRate

        // Stage 1: anti-alias and decimate to ~11 kHz so the low-cutoff filter is well conditioned.
        let firstFactor = max(1, Int(rate / 11_025))
        if firstFactor > 1 {
            var antiAlias = ButterworthLowPass(order: 6, cutoff: 0.4 * rate / Double(firstFactor), sampleRate: rate)
            samples = decimate(antiAlias.process(samples), by: firstFactor)
            rate /= Double(firstFactor)
        }

        // Stage 2: the bass low-pass itself, then decimate so Nyquist stays well above the cutoff.
        var lowPass = ButterworthLowPass(order: 8, cutoff: cutoff, sampleRate: rate)
        samples = lowPass.process(samples)
        let filterRate = rate
        let secondFactor = max(1, Int(rate / max(targetRate, 4 * cutoff)))
        if secondFactor > 1 {
            samples = decimate(samples, by: secondFactor)
            rate /= Double(secondFactor)
        }
        return Output(samples: samples, sampleRate: rate, filterSampleRate: filterRate)
    }

    /// Keeps every `factor`-th sample (input must already be band-limited).
    public static func decimate(_ input: [Float], by factor: Int) -> [Float] {
        guard factor > 1, input.count >= factor else { return input }
        return vDSP.downsample(input, decimationFactor: factor, filter: [1])
    }
}
