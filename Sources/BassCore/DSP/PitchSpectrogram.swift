import Foundation

/// A time × pitch magnitude matrix. Frame `t` is centred at `t * hopDuration` seconds.
/// Bins are ordered low → high pitch; `binMidi[k]` is the (fractional) MIDI pitch at the bin centre.
public struct PitchSpectrogram: Sendable {
    public var frameCount: Int
    public var binCount: Int
    /// Frame-major storage: `values[frame * binCount + bin]`.
    public var values: [Float]
    public var hopDuration: Double
    public var binMidi: [Double]

    public init(frameCount: Int, binCount: Int, values: [Float], hopDuration: Double, binMidi: [Double]) {
        precondition(values.count == frameCount * binCount)
        self.frameCount = frameCount
        self.binCount = binCount
        self.values = values
        self.hopDuration = hopDuration
        self.binMidi = binMidi
    }

    public var duration: Double { Double(frameCount) * hopDuration }

    public func value(frame: Int, bin: Int) -> Float {
        values[frame * binCount + bin]
    }

    public func frame(_ index: Int) -> ArraySlice<Float> {
        values[(index * binCount)..<((index + 1) * binCount)]
    }

    /// Nearest frame index for a time (clamped).
    public func frameIndex(at time: Double) -> Int {
        min(max(Int((time / hopDuration).rounded()), 0), max(frameCount - 1, 0))
    }

    public func time(ofFrame index: Int) -> Double {
        Double(index) * hopDuration
    }

    /// Largest value (useful for normalisation).
    public var maximum: Float { values.max() ?? 0 }

    /// Value at the given quantile (0…1) over all cells, computed on a subsample for speed.
    public func quantile(_ q: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let stride = max(1, values.count / 200_000)
        var sample: [Float] = []
        sample.reserveCapacity(values.count / stride + 1)
        var i = 0
        while i < values.count {
            sample.append(values[i])
            i += stride
        }
        sample.sort()
        let index = min(sample.count - 1, max(0, Int(Double(sample.count - 1) * q)))
        return sample[index]
    }
}
