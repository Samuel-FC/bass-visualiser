import Accelerate
import Foundation

/// Per-note salience from a log-frequency spectrogram, in the spirit of NNLS-Chroma (Mauch & Dixon 2010).
///
/// Each frame is explained as a non-negative mix of note templates (harmonic series with decaying
/// partials, shaped by the CQT's frequency response and the bass low-pass) plus one flat "noise" atom
/// that soaks up broadband energy such as drums. Explaining the harmonics of a low note through that
/// note's own template is what keeps strong 2nd/3rd partials from showing up as separate, higher notes.
public struct HarmonicSalience: Sendable {
    public struct Parameters: Sendable, Hashable, Codable {
        /// Amplitude ratio between successive partials in the note templates.
        public var harmonicDecay: Double = 0.8
        public var harmonicCount: Int = 8
        public var iterations: Int = 40

        public init(harmonicDecay: Double = 0.8, harmonicCount: Int = 8, iterations: Int = 40) {
            self.harmonicDecay = harmonicDecay
            self.harmonicCount = harmonicCount
            self.iterations = iterations
        }
    }

    public let parameters: Parameters
    public let noteMidi: [Int]
    /// Dictionary, bins × atoms, row-major (`dictionary[bin * atomCount + atom]`). The last atom is flat.
    public let dictionary: [Float]
    public let binCount: Int
    public var atomCount: Int { noteMidi.count + 1 }

    public init(transform: ConstantQTransform, lowPass: ButterworthLowPass?, parameters: Parameters = .init()) {
        self.parameters = parameters
        let config = transform.configuration
        let notes = Array(config.minMidi...config.maxMidi)
        self.noteMidi = notes
        let bins = config.binCount
        self.binCount = bins
        let atoms = notes.count + 1
        let topFrequency = transform.frequencies.last ?? 1

        var w = [Float](repeating: 0, count: bins * atoms)
        for (atom, midi) in notes.enumerated() {
            let fundamental = Pitch.frequency(midi: midi)
            for harmonic in 1...max(parameters.harmonicCount, 1) {
                let frequency = fundamental * Double(harmonic)
                if frequency > topFrequency * 1.06 { break }
                var amplitude = pow(parameters.harmonicDecay, Double(harmonic - 1))
                if let lowPass { amplitude *= lowPass.magnitude(at: frequency) }
                guard amplitude > 1e-4 else { continue }
                let partialMidi = Pitch.midi(frequency: frequency)
                for bin in 0..<bins where abs(config.midi(ofBin: bin) - partialMidi) < 3 {
                    w[bin * atoms + atom] += Float(amplitude * transform.response(bin: bin, frequency: frequency))
                }
            }
        }
        for bin in 0..<bins { w[bin * atoms + notes.count] = 1 }

        // Unit-norm columns.
        for atom in 0..<atoms {
            var norm: Float = 0
            for bin in 0..<bins { norm += w[bin * atoms + atom] * w[bin * atoms + atom] }
            norm = norm.squareRoot()
            guard norm > 0 else { continue }
            for bin in 0..<bins { w[bin * atoms + atom] /= norm }
        }
        self.dictionary = w
    }

    /// Note salience (frames × notes) for a CQT magnitude spectrogram.
    public func salience(of spectrogram: PitchSpectrogram) -> PitchSpectrogram {
        precondition(spectrogram.binCount == binCount)
        let frames = spectrogram.frameCount
        let atoms = atomCount
        let bins = binCount
        let t = vDSP_Length(frames), a = vDSP_Length(atoms), b = vDSP_Length(bins)

        // WtV (frames × atoms) = V (frames × bins) · W (bins × atoms)
        var wtv = [Float](repeating: 0, count: frames * atoms)
        vDSP_mmul(spectrogram.values, 1, dictionary, 1, &wtv, 1, t, a, b)

        // Gram matrix G = Wᵀ W (atoms × atoms)
        var wT = [Float](repeating: 0, count: atoms * bins)
        vDSP_mtrans(dictionary, 1, &wT, 1, a, b)
        var gram = [Float](repeating: 0, count: atoms * atoms)
        vDSP_mmul(wT, 1, dictionary, 1, &gram, 1, a, a, b)

        // Multiplicative updates: H ← H ⊙ WtV ⊘ (H·G + ε)
        let epsilon: Float = 1e-9
        var h = wtv.map { max($0, 1e-6) }
        var denominator = [Float](repeating: 0, count: frames * atoms)
        for _ in 0..<max(parameters.iterations, 1) {
            vDSP_mmul(h, 1, gram, 1, &denominator, 1, t, a, a)
            vDSP.add(epsilon, denominator, result: &denominator)
            vDSP.multiply(h, wtv, result: &h)
            vDSP.divide(h, denominator, result: &h)
        }

        // Drop the flat atom.
        let notes = noteMidi.count
        var values = [Float](repeating: 0, count: frames * notes)
        for frame in 0..<frames {
            for note in 0..<notes {
                values[frame * notes + note] = h[frame * atoms + note]
            }
        }
        return PitchSpectrogram(
            frameCount: frames,
            binCount: notes,
            values: values,
            hopDuration: spectrogram.hopDuration,
            binMidi: noteMidi.map(Double.init)
        )
    }
}
