import Accelerate
import Foundation

/// Chordino-style chord estimation (after Mauch's NNLS-Chroma / Chordino):
/// log-frequency spectrum → NNLS note salience → treble and bass chroma → beat-synchronous
/// template matching → Viterbi smoothing with a strong preference for keeping the chord.
public struct ChordEstimator: Sendable {
    public struct Parameters: Sendable, Hashable, Codable {
        /// Probability of keeping the chord from one beat to the next.
        public var selfTransition: Double = 0.9
        /// Weight of the bass chroma (root / slash bass) in the chord score.
        public var bassWeight: Double = 0.35
        /// Sharpness of the emission model.
        public var emissionScale: Double = 12
        /// Chroma energy (relative) below which "N" (no chord) wins.
        public var silenceLevel: Double = 0.12
        /// Small penalty for 4-note and altered chords so plain triads win ties.
        public var complexityPenalty: Double = 0.04

        public init() {}
    }

    public var parameters: Parameters

    public init(parameters: Parameters = .init()) {
        self.parameters = parameters
    }

    /// Per-frame 12-bin chroma (frame-major) with its hop.
    public struct Chroma: Sendable {
        public var treble: [[Float]]
        public var bass: [[Float]]
        public var hop: Double
    }

    /// Treble and bass chroma of `audio` (full mix or a stem without bass).
    public static func chroma(of audio: MonoAudio) -> Chroma {
        // Down to ~11 kHz: enough for chord tones up to A6 and their lower partials.
        var samples = audio.samples
        var rate = audio.sampleRate
        let factor = max(1, Int(rate / 11_025))
        if factor > 1 {
            var antiAlias = ButterworthLowPass(order: 8, cutoff: 0.4 * rate / Double(factor), sampleRate: rate)
            samples = BassPreprocessor.decimate(antiAlias.process(samples), by: factor)
            rate /= Double(factor)
        }
        let config = ConstantQConfiguration(minMidi: 33, maxMidi: 93, binsPerSemitone: 3, resolution: 1, hopSeconds: 0.046)
        let cqt = ConstantQTransform(configuration: config, sampleRate: rate)
        let spectrum = cqt.transform(samples)
        let salience = HarmonicSalience(
            transform: cqt, lowPass: nil,
            parameters: .init(harmonicDecay: 0.7, harmonicCount: 20, iterations: 30, drumAtoms: false)
        ).salience(of: spectrum)

        // NNLS-Chroma-like profiles: bass centred on E2, treble on D4.
        let notes = salience.binMidi.map { Int($0.rounded()) }
        let bassWeights = notes.map { $0 <= 56 ? Float(exp(-0.5 * pow(Double($0 - 40) / 7, 2))) : 0 }
        let trebleWeights = notes.map { $0 >= 45 ? Float(exp(-0.5 * pow(Double($0 - 62) / 12, 2))) : 0 }
        var treble = [[Float]](repeating: [Float](repeating: 0, count: 12), count: salience.frameCount)
        var bass = treble
        for f in 0..<salience.frameCount {
            let row = salience.frame(f)
            for (k, value) in row.enumerated() {
                let pc = notes[k] % 12
                treble[f][pc] += value * trebleWeights[k]
                bass[f][pc] += value * bassWeights[k]
            }
        }
        return Chroma(treble: treble, bass: bass, hop: salience.hopDuration)
    }

    /// Bass chroma from an existing bass-note salience (e.g. of a separated bass stem).
    public static func bassChroma(from salience: PitchSpectrogram, frames: Int, hop: Double) -> [[Float]] {
        var out = [[Float]](repeating: [Float](repeating: 0, count: 12), count: frames)
        let notes = salience.binMidi.map { Int($0.rounded()) }
        for f in 0..<frames {
            let source = salience.frameIndex(at: Double(f) * hop)
            let row = salience.frame(source)
            for (k, value) in row.enumerated() { out[f][notes[k] % 12] += value }
        }
        return out
    }

    struct Candidate {
        var root: Int?
        var quality: ChordLabel.Quality
        var template: [Float]
    }

    static let candidates: [Candidate] = {
        var list: [Candidate] = [Candidate(root: nil, quality: .major, template: [Float](repeating: 0, count: 12))]
        for quality in ChordLabel.Quality.allCases {
            for root in 0..<12 {
                var template = [Float](repeating: 0, count: 12)
                for (i, interval) in quality.intervals.enumerated() {
                    template[(root + interval) % 12] = i == 0 ? 1.0 : (interval == 7 ? 0.9 : 0.8)
                }
                list.append(Candidate(root: root, quality: quality, template: template))
            }
        }
        return list
    }()

    /// Beat-synchronous chord labels between 0 and `duration`.
    public func estimate(chroma: Chroma, beats: [Double], duration: Double) -> [ChordLabel] {
        let p = parameters
        let boundaries = (beats.filter { $0 > 0 && $0 < duration } + [duration]).sorted()
        guard boundaries.count >= 2 else { return [] }
        var starts = [0.0] + boundaries.dropLast()
        if let first = boundaries.first, first < 0.05 { starts.removeFirst() }
        let segments = zip(starts, boundaries).filter { $0.1 - $0.0 > 0.02 }

        // Mean chroma per beat.
        func average(_ frames: [[Float]], _ s: Double, _ e: Double) -> [Float] {
            let a = max(0, Int(s / chroma.hop)), b = min(frames.count, max(a + 1, Int(e / chroma.hop)))
            var sum = [Float](repeating: 0, count: 12)
            guard a < b else { return sum }
            for f in a..<b { vDSP.add(sum, frames[f], result: &sum) }
            return vDSP.divide(sum, Float(b - a))
        }
        let trebleBeats = segments.map { average(chroma.treble, $0.0, $0.1) }
        let bassBeats = segments.map { average(chroma.bass, $0.0, $0.1) }
        let energies = trebleBeats.map { Double($0.reduce(0, +)) }
        let reference = energies.sorted()[Int(Double(energies.count - 1) * 0.9)]

        // Emission scores.
        let candidates = Self.candidates
        var emission = [[Double]](repeating: [Double](repeating: 0, count: candidates.count), count: segments.count)
        for (t, (treble, bassChroma)) in zip(trebleBeats, bassBeats).enumerated() {
            let norm = max(Double(treble.max() ?? 0), 1e-9)
            let bassNorm = max(Double(bassChroma.max() ?? 0), 1e-9)
            let level = reference > 0 ? energies[t] / reference : 0
            for (c, candidate) in candidates.enumerated() {
                var score: Double
                if let root = candidate.root {
                    // Cosine-like fit of chord tones minus energy on non-chord tones.
                    var inside = 0.0, outside = 0.0, weight = 0.0
                    for pc in 0..<12 {
                        let v = Double(treble[pc]) / norm
                        if candidate.template[pc] > 0 {
                            inside += v * Double(candidate.template[pc])
                            weight += Double(candidate.template[pc])
                        } else {
                            outside += v
                        }
                    }
                    score = inside / weight - 0.5 * outside / Double(12 - candidate.quality.intervals.count)
                    score += p.bassWeight * Double(bassChroma[root]) / bassNorm
                    if candidate.quality.intervals.count > 3 || candidate.quality == .diminished || candidate.quality == .suspended4 {
                        score -= p.complexityPenalty
                    }
                } else {
                    score = level < p.silenceLevel ? 1.0 : 0.15
                }
                emission[t][c] = p.emissionScale * score
            }
        }

        // Viterbi.
        let n = candidates.count
        let stay = log(p.selfTransition), move = log((1 - p.selfTransition) / Double(n - 1))
        var score = emission[0]
        var back = [[Int]](repeating: [Int](repeating: 0, count: n), count: segments.count)
        for t in 1..<segments.count {
            let bestPrevious = score.indices.max { score[$0] < score[$1] } ?? 0
            var next = [Double](repeating: 0, count: n)
            for c in 0..<n {
                let keep = score[c] + stay
                let change = score[bestPrevious] + move
                if keep >= change {
                    next[c] = keep
                    back[t][c] = c
                } else {
                    next[c] = change
                    back[t][c] = bestPrevious
                }
                next[c] += emission[t][c]
            }
            score = next
        }
        var path = [Int](repeating: 0, count: segments.count)
        path[segments.count - 1] = score.indices.max { score[$0] < score[$1] } ?? 0
        for t in stride(from: segments.count - 1, to: 0, by: -1) { path[t - 1] = back[t][path[t]] }

        // Merge beats into labels; detect slash bass.
        var labels: [ChordLabel] = []
        var t = 0
        while t < segments.count {
            var u = t
            while u + 1 < segments.count && path[u + 1] == path[t] { u += 1 }
            let candidate = candidates[path[t]]
            var label = ChordLabel(start: segments[t].0, end: segments[u].1, root: candidate.root, quality: candidate.quality)
            if let root = candidate.root {
                var bassSum = [Float](repeating: 0, count: 12)
                for k in t...u { vDSP.add(bassSum, bassBeats[k], result: &bassSum) }
                if let strongest = bassSum.indices.max(by: { bassSum[$0] < bassSum[$1] }),
                   strongest != root, label.pitchClasses.contains(strongest),
                   bassSum[strongest] > 1.4 * bassSum[root] {
                    label.bass = strongest
                }
            }
            labels.append(label)
            t = u + 1
        }
        return labels
    }

    /// The beat phase (0 ..< beatsPerBar) where chord changes cluster — usually beat 1.
    /// A change on an off-beat 8th counts for the *following* beat: bands often anticipate the bar
    /// line by an 8th ("pushes"). Each change is weighted by how long the new chord lasts (up to two
    /// bars), so brief flickers matter less. `strength` is the winner's share; `margin` its ratio to
    /// the runner-up. Returns nil when there's too little evidence.
    public static func downbeatPhase(chords: [ChordLabel], beats: [Double], beatsPerBar: Int) -> (phase: Int, strength: Double, margin: Double)? {
        guard beats.count > beatsPerBar * 4, let first = beats.first else { return nil }
        let beat = (beats.last! - first) / Double(max(beats.count - 1, 1))
        let bar = beat * Double(beatsPerBar)
        var counts = [Double](repeating: 0, count: beatsPerBar)
        var changes = 0
        for chord in chords.dropFirst() where !chord.isNoChord {
            let eighths = Int(((chord.start - first) / (beat / 2)).rounded())
            let index = eighths % 2 == 0 ? eighths / 2 : (eighths + 1) / 2
            guard index >= 0 else { continue }
            counts[index % beatsPerBar] += min(chord.end - chord.start, 2 * bar)
            changes += 1
        }
        let total = counts.reduce(0, +)
        guard changes >= 6, total > 0 else { return nil }
        let order = counts.indices.sorted { counts[$0] > counts[$1] }
        let margin = counts[order[1]] > 0 ? counts[order[0]] / counts[order[1]] : .infinity
        return (order[0], counts[order[0]] / total, margin)
    }
}
