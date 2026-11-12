import Accelerate
import Foundation

/// A per-frame detection function sampled at `frameRate` (value t ↔ time t / frameRate).
public struct OnsetEnvelope: Sendable {
    public var values: [Float]
    public var frameRate: Double

    public init(values: [Float], frameRate: Double) {
        self.values = values
        self.frameRate = frameRate
    }

    public func value(at time: Double) -> Float {
        let position = time * frameRate
        let index = Int(position)
        guard index >= 0, index + 1 < values.count else { return 0 }
        let fraction = Float(position - Double(index))
        return values[index] * (1 - fraction) + values[index + 1] * fraction
    }
}

/// Log-compressed spectral-flux onset detection with adaptive (moving median) peak picking.
public enum OnsetDetector {
    /// Spectral flux of `signal` using a Hann-windowed STFT of `windowSize` samples.
    /// Frames are centred at multiples of the hop. The result is normalised to a 0…1 range (99th percentile = 1).
    /// `maxFrequency` limits the flux to a band (e.g. the bass register), ignoring splatter above it.
    public static func spectralFlux(
        _ signal: [Float],
        sampleRate: Double,
        windowSize: Int,
        hopSeconds: Double = 0.01,
        compression: Float = 100,
        maxFrequency: Double? = nil,
        minFrequency: Double? = nil,
        lag: Int = 1
    ) -> OnsetEnvelope {
        var size = 16
        while size < windowSize { size <<= 1 }
        let hop = max(1, Int((hopSeconds * sampleRate).rounded()))
        let frameRate = sampleRate / Double(hop)
        let frameCount = max(1, Int(ceil(Double(signal.count) / Double(hop))))
        let half = size / 2
        var binCount = size / 2
        if let maxFrequency {
            binCount = min(binCount, max(2, Int(maxFrequency / sampleRate * Double(size)) + 1))
        }
        let firstBin = minFrequency.map { min(binCount - 1, max(0, Int($0 / sampleRate * Double(size)))) } ?? 0

        var padded = [Float](repeating: 0, count: half + signal.count + size)
        padded.replaceSubrange(half..<(half + signal.count), with: signal)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)

        guard let dft = try? vDSP.DiscreteFourierTransform(
            count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self
        ) else { return OnsetEnvelope(values: [], frameRate: frameRate) }

        let zeros = [Float](repeating: 0, count: size)
        var frame = [Float](repeating: 0, count: size)
        var real = [Float](repeating: 0, count: size)
        var imag = [Float](repeating: 0, count: size)
        // Ring of the last `lag` log-spectra; flux compares frame t with frame t − lag, which suppresses
        // the frame-to-frame ripple of very low notes inside short windows (cf. SuperFlux).
        let lag = max(1, lag)
        var history = [[Float]](repeating: [Float](repeating: 0, count: binCount), count: lag)
        var current = [Float](repeating: 0, count: binCount)
        var diff = [Float](repeating: 0, count: binCount)
        var flux = [Float](repeating: 0, count: frameCount)

        for t in 0..<frameCount {
            let offset = t * hop
            vDSP.multiply(padded[offset..<(offset + size)], window, result: &frame)
            dft.transform(inputReal: frame, inputImaginary: zeros, outputReal: &real, outputImaginary: &imag)
            for k in 0..<binCount {
                current[k] = k < firstBin ? 0 : log1pf(compression * (real[k] * real[k] + imag[k] * imag[k]).squareRoot())
            }
            let slot = t % lag
            if t >= lag {
                vDSP.subtract(current, history[slot], result: &diff)
                vDSP.clip(diff, to: 0...Float.greatestFiniteMagnitude, result: &diff)
                flux[t] = vDSP.sum(diff)
            }
            swap(&history[slot], &current)
        }

        // Normalise so typical strong onsets are ≈ 1.
        let sorted = flux.sorted()
        let reference = sorted.isEmpty ? 1 : max(sorted[Int(Double(sorted.count - 1) * 0.99)], 1e-6)
        vDSP.divide(flux, reference, result: &flux)
        vDSP.clip(flux, to: 0...2, result: &flux)
        return OnsetEnvelope(values: flux, frameRate: frameRate)
    }

    /// Onset times (seconds) from local maxima that exceed a moving median by `delta`.
    /// Peaks closer than `minimumInterval` are merged, keeping the stronger one.
    public static func peaks(
        in envelope: OnsetEnvelope,
        delta: Float = 0.25,
        medianSeconds: Double = 0.3,
        neighbourhoodSeconds: Double = 0.03,
        minimumInterval: Double = 0.06
    ) -> [Double] {
        let values = envelope.values
        guard values.count > 2 else { return [] }
        let medianRadius = max(1, Int(medianSeconds * envelope.frameRate / 2))
        let peakRadius = max(1, Int(neighbourhoodSeconds * envelope.frameRate))
        let minimumGap = Int(minimumInterval * envelope.frameRate)

        var onsets: [Double] = []
        var lastIndex = -Int.max / 2
        var lastValue: Float = 0
        var window: [Float] = []
        window.reserveCapacity(2 * medianRadius + 1)

        for t in 0..<values.count {
            let v = values[t]
            guard v > delta else { continue }
            let lo = max(0, t - peakRadius), hi = min(values.count - 1, t + peakRadius)
            var isPeak = true
            for j in lo...hi where values[j] > v || (values[j] == v && j < t) {
                isPeak = false
                break
            }
            guard isPeak else { continue }

            window.removeAll(keepingCapacity: true)
            window.append(contentsOf: values[max(0, t - medianRadius)...min(values.count - 1, t + medianRadius)])
            window.sort()
            let median = window[window.count / 2]
            guard v >= median + delta else { continue }

            if t - lastIndex >= minimumGap {
                onsets.append(Double(t) / envelope.frameRate)
                lastIndex = t
                lastValue = v
            } else if v > lastValue {
                onsets[onsets.count - 1] = Double(t) / envelope.frameRate
                lastIndex = t
                lastValue = v
            }
        }
        return onsets
    }
}
