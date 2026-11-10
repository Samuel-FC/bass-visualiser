import Accelerate
import Foundation

/// Turns per-frame note salience into discrete notes: a Viterbi path over {silence, note₀…noteₙ}
/// (monophonic bass), segmentation of that path, splitting of repeated pitches at onsets and
/// snapping of note starts to detected onsets.
public struct NoteTracker: Sendable {
    public struct Parameters: Sendable, Hashable, Codable {
        /// 0…1. Higher finds quieter notes (lower silence threshold).
        public var sensitivity: Double = 0.5
        /// Cost of changing pitch between frames (reduced at onsets).
        public var pitchChangeCost: Double = 3.0
        /// Cost of switching between silence and a note.
        public var silenceSwitchCost: Double = 2.0
        /// Multiplier applied to switch costs on onset frames (≪ 1 lets the path change there).
        public var onsetDiscount: Double = 0.15
        /// Exponent sharpening the salience distribution.
        public var contrast: Double = 2.0
        public var minimumDuration: Double = 0.06
        /// Maximum distance (s) for snapping a note start to an onset.
        public var onsetSnap: Double = 0.15
        /// Highest note the tracker may output (the bass ceiling). Higher pitches are still shown in
        /// the heatmap but never become notes; this is what keeps vocals and keys out of the tab.
        public var highestNote: Int = 55
        /// Pitches above this need increasingly more evidence (soft bass prior).
        public var typicalCeiling: Int = 48
        /// Extra cost per semitone above `typicalCeiling`.
        public var highNotePenalty: Double = 0.25
        /// "The bass is the lowest voice": a lower salience peak with at least this fraction of the
        /// frame's strongest note is preferred over louder, higher ones. 0 disables.
        public var lowestVoiceRatio: Double = 0.35
        /// Median smoothing of the salience over this many frames (odd).
        public var smoothingFrames: Int = 5
        /// 0…1. Removes short, weak notes (typically kick drums and bleed): a note survives when
        /// velocity × min(1, duration / 250 ms) ≥ 0.05 + 0.3 · cleanup. 0 keeps everything.
        public var cleanup: Double = 0.5

        var minimumStrength: Double { cleanup <= 0 ? 0 : 0.05 + 0.3 * min(max(cleanup, 0), 1) }

        public init() {}

        /// Silence threshold relative to the reference salience.
        var threshold: Double { 0.32 - 0.27 * min(max(sensitivity, 0), 1) }
    }

    public var parameters: Parameters

    public init(parameters: Parameters = .init()) {
        self.parameters = parameters
    }

    /// - Parameters:
    ///   - salience: frames × notes (from `HarmonicSalience`).
    ///   - onsets: onset times in seconds (bass onsets).
    public func track(salience: PitchSpectrogram, onsets: [Double]) -> [Note] {
        let frames = salience.frameCount
        let p = parameters
        // Only pitches up to the bass ceiling are candidate states.
        let allowed = (0..<salience.binCount).filter { Int(salience.binMidi[$0].rounded()) <= p.highestNote }
        let notes = allowed.count
        guard frames > 1, notes > 0 else { return [] }
        let hop = salience.hopDuration
        let allowedMidi = allowed.map { Int(salience.binMidi[$0].rounded()) }

        // Smoothed salience of the allowed notes (frames × notes).
        let smoothed = Self.smoothedColumns(salience, bins: allowed, length: p.smoothingFrames)

        // Normalise by a robust reference from the bass range only (a loud vocal elsewhere must not
        // make the bass look quiet): the 98th percentile of per-frame maxima.
        var frameMax = [Float](repeating: 0, count: frames)
        for t in 0..<frames {
            frameMax[t] = vDSP.maximum(smoothed[(t * notes)..<((t + 1) * notes)])
        }
        let sortedMax = frameMax.sorted()
        let reference = max(sortedMax[Int(Double(frames - 1) * 0.98)], 1e-9)
        let prior = allowedMidi.map { exp(-p.highNotePenalty * Double(max(0, $0 - p.typicalCeiling))) }

        // Onset frames (±1 frame).
        var isOnset = [Bool](repeating: false, count: frames)
        for time in onsets {
            let centre = Int((time / hop).rounded())
            for t in max(0, centre - 1)...min(frames - 1, max(0, centre + 1)) { isOnset[t] = true }
        }

        // Emission costs: −log of a softmax-like distribution over {silence, notes}, with the bass
        // prior and the lowest-voice rule applied to the note weights.
        let states = notes + 1 // state 0 = silence
        let gamma = p.contrast
        let silenceWeight = pow(p.threshold, gamma)
        var emission = [Double](repeating: 0, count: frames * states)
        var weights = [Double](repeating: 0, count: notes)
        for t in 0..<frames {
            let base = t * notes
            var strongest: Float = 0
            for n in 0..<notes {
                let value = smoothed[base + n]
                strongest = max(strongest, value)
                weights[n] = pow(Double(value / reference), gamma) * prior[n]
            }
            // Lowest-voice rule: only when the strongest candidate sits above the bass register
            // (vocals, keys). Inside the register it would promote kick drums over real bass notes.
            let strongestIndex = (0..<notes).max { smoothed[base + $0] < smoothed[base + $1] } ?? 0
            if p.lowestVoiceRatio > 0, strongest / reference >= Float(p.threshold),
               allowedMidi[strongestIndex] > p.typicalCeiling {
                let floor = strongest * Float(p.lowestVoiceRatio)
                for n in 0..<notes where allowedMidi[n] <= p.typicalCeiling {
                    let value = smoothed[base + n]
                    let isPeak = (n == 0 || value >= smoothed[base + n - 1]) && (n == notes - 1 || value >= smoothed[base + n + 1])
                    if value >= floor, isPeak {
                        weights[n] = max(weights[n], (weights.max() ?? 0) * 1.1)
                        break
                    }
                }
            }
            let total = silenceWeight + weights.reduce(0, +)
            emission[t * states] = -log(silenceWeight / total)
            for n in 0..<notes {
                emission[t * states + n + 1] = -log(max(weights[n], 1e-12) / total)
            }
        }

        // Viterbi with a structured transition model (O(frames · states)).
        var cost = Array(emission[0..<states])
        var next = [Double](repeating: 0, count: states)
        var back = [UInt8](repeating: 0, count: frames * states)
        for t in 1..<frames {
            let discount = isOnset[t] ? p.onsetDiscount : 1
            let change = p.pitchChangeCost * discount
            let on = p.silenceSwitchCost * discount
            let off = p.silenceSwitchCost

            // Best and second-best note states at t−1.
            var best = (state: 1, cost: Double.infinity), second = (state: 1, cost: Double.infinity)
            for s in 1..<states {
                let c = cost[s]
                if c < best.cost {
                    second = best
                    best = (s, c)
                } else if c < second.cost {
                    second = (s, c)
                }
            }
            // Silence.
            if cost[0] <= best.cost + off {
                next[0] = cost[0]
                back[t * states] = 0
            } else {
                next[0] = best.cost + off
                back[t * states] = UInt8(best.state)
            }
            // Notes.
            for s in 1..<states {
                var bestPrev = s
                var bestCost = cost[s]
                let other = best.state == s ? second : best
                if other.cost + change < bestCost {
                    bestCost = other.cost + change
                    bestPrev = other.state
                }
                if cost[0] + on < bestCost {
                    bestCost = cost[0] + on
                    bestPrev = 0
                }
                next[s] = bestCost + emission[t * states + s]
                back[t * states + s] = UInt8(bestPrev)
            }
            next[0] += emission[t * states]
            swap(&cost, &next)
        }

        var path = [Int](repeating: 0, count: frames)
        path[frames - 1] = cost.indices.min { cost[$0] < cost[$1] } ?? 0
        for t in stride(from: frames - 1, to: 0, by: -1) {
            path[t - 1] = Int(back[t * states + path[t]])
        }

        // Segments of constant note state.
        struct Segment { var state: Int; var start: Int; var end: Int } // [start, end)
        var segments: [Segment] = []
        var runStart = 0
        for t in 1...frames where t == frames || path[t] != path[runStart] {
            if path[runStart] != 0 {
                segments.append(Segment(state: path[runStart], start: runStart, end: t))
            }
            runStart = t
        }

        // Convert to notes, splitting repeated pitches at onsets inside a segment.
        let sortedOnsets = onsets.sorted()
        var result: [Note] = []
        for segment in segments {
            let midi = allowedMidi[segment.state - 1]
            var start = Double(segment.start) * hop
            let end = Double(segment.end) * hop
            start = snap(start, to: sortedOnsets, within: p.onsetSnap)
            let inner = sortedOnsets.filter { $0 > start + p.minimumDuration && $0 < end - p.minimumDuration }
            var boundaries = [start] + inner + [end]
            boundaries = boundaries.sorted()
            for i in 0..<(boundaries.count - 1) {
                let s = boundaries[i], e = boundaries[i + 1]
                guard e - s >= p.minimumDuration else { continue }
                let (confidence, velocity) = strength(of: allowed[segment.state - 1], from: s, to: e, in: salience, reference: reference)
                result.append(Note(midi: midi, start: s, end: e, confidence: confidence, velocity: velocity))
            }
        }

        // Drop short, weak notes (kick drums, bleed).
        let minimumStrength = p.minimumStrength
        result.removeAll { Double($0.velocity) * min(1, $0.duration / 0.25) < minimumStrength }

        // Keep notes monophonic after snapping: trim any overlap with the following note.
        result.sort { $0.start < $1.start }
        var cleaned: [Note] = []
        for var note in result {
            if var last = cleaned.last, last.end > note.start {
                last.end = note.start
                cleaned[cleaned.count - 1] = last
                if last.duration < p.minimumDuration { cleaned.removeLast() }
            }
            if note.duration >= p.minimumDuration {
                note.end = max(note.end, note.start + p.minimumDuration)
                cleaned.append(note)
            }
        }
        return cleaned
    }

    /// Per-note running median over `length` frames, returned frame-major for the given bins.
    static func smoothedColumns(_ salience: PitchSpectrogram, bins: [Int], length: Int) -> [Float] {
        let frames = salience.frameCount
        let notes = bins.count
        var out = [Float](repeating: 0, count: frames * notes)
        let radius = max(0, length / 2)
        var window = [Float]()
        window.reserveCapacity(2 * radius + 1)
        for (k, bin) in bins.enumerated() {
            for t in 0..<frames {
                if radius == 0 {
                    out[t * notes + k] = salience.values[t * salience.binCount + bin]
                    continue
                }
                window.removeAll(keepingCapacity: true)
                for u in max(0, t - radius)...min(frames - 1, t + radius) {
                    window.append(salience.values[u * salience.binCount + bin])
                }
                window.sort()
                out[t * notes + k] = window[window.count / 2]
            }
        }
        return out
    }

    private func snap(_ time: Double, to onsets: [Double], within tolerance: Double) -> Double {
        guard let nearest = onsets.min(by: { abs($0 - time) < abs($1 - time) }), abs(nearest - time) <= tolerance else {
            return time
        }
        return nearest
    }

    private func strength(of note: Int, from start: Double, to end: Double, in salience: PitchSpectrogram, reference: Float) -> (Float, Float) {
        let first = salience.frameIndex(at: start)
        let last = max(first, salience.frameIndex(at: end) - 1)
        var sum: Float = 0
        var peak: Float = 0
        var dominance: Float = 0
        for t in first...last {
            let row = salience.frame(t)
            let value = row[row.startIndex + note]
            sum += value
            peak = max(peak, value)
            let total = row.reduce(0, +)
            dominance += total > 0 ? value / total : 0
        }
        let count = Float(last - first + 1)
        let confidence = min(1, dominance / count * 1.5)
        let velocity = min(1, peak / reference)
        return (confidence, velocity)
    }
}
