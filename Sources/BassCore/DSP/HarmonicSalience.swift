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
        /// Adds kick-drum atoms so kick energy (40–70 Hz thumps with a downward pitch sweep) is
        /// explained as drums instead of as low bass notes.
        public var drumAtoms: Bool = true

        public init(harmonicDecay: Double = 0.8, harmonicCount: Int = 8, iterations: Int = 40, drumAtoms: Bool = true) {
            self.harmonicDecay = harmonicDecay
            self.harmonicCount = harmonicCount
            self.iterations = iterations
            self.drumAtoms = drumAtoms
        }
    }

    public let parameters: Parameters
    public let noteMidi: [Int]
    /// Dictionary, bins × atoms, row-major (`dictionary[bin * atomCount + atom]`).
    /// Atoms: one per note, then a flat "noise" atom, then the kick-drum atoms (if enabled).
    public let dictionary: [Float]
    public let binCount: Int
    public let atomCount: Int

    /// Final pitches (Hz) of the modelled kick drums.
    static let kickFrequencies: [Double] = [40, 45, 50, 56, 63, 71]

    public init(transform: ConstantQTransform, lowPass: ButterworthLowPass?, parameters: Parameters = .init()) {
        self.parameters = parameters
        let config = transform.configuration
        let notes = Array(config.minMidi...config.maxMidi)
        self.noteMidi = notes
        let bins = config.binCount
        self.binCount = bins
        let kicks = parameters.drumAtoms ? Self.kickProfiles(transform: transform) : []
        let atoms = notes.count + 1 + kicks.count
        self.atomCount = atoms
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
        for (k, profile) in kicks.enumerated() {
            for bin in 0..<bins { w[bin * atoms + notes.count + 1 + k] = profile[bin] }
        }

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

    /// CQT magnitude profiles of synthetic kick drums (pitch sweep from 2.6·f down to f, ~110 ms
    /// decay), averaged over the first 250 ms, as seen through this transform.
    static func kickProfiles(transform: ConstantQTransform) -> [[Float]] {
        let rate = transform.sampleRate
        let onset = 0.1
        let length = Int(0.7 * rate)
        return kickFrequencies.map { final in
            var signal = [Float](repeating: 0, count: length)
            var phase = 0.0
            for i in Int(onset * rate)..<length {
                let t = Double(i) / rate - onset
                let frequency = final + 1.6 * final * exp(-t * 25)
                phase += 2 * .pi * frequency / rate
                signal[i] = Float(exp(-t * 9) * sin(phase))
            }
            let spectrogram = transform.transform(signal)
            var profile = [Float](repeating: 0, count: spectrogram.binCount)
            let first = spectrogram.frameIndex(at: onset)
            let last = spectrogram.frameIndex(at: onset + 0.25)
            for frame in first...last {
                for bin in 0..<spectrogram.binCount {
                    profile[bin] += spectrogram.value(frame: frame, bin: bin)
                }
            }
            return profile
        }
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
