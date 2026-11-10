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
        public var onsetSnap: Double = 0.09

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
        let notes = salience.binCount
        guard frames > 1, notes > 0 else { return [] }
        let hop = salience.hopDuration
        let p = parameters

        // Normalise by a robust reference: the 98th percentile of per-frame maxima.
        var frameMax = [Float](repeating: 0, count: frames)
        for t in 0..<frames {
            frameMax[t] = vDSP.maximum(salience.frame(t))
        }
        let sortedMax = frameMax.sorted()
        let reference = max(sortedMax[Int(Double(frames - 1) * 0.98)], 1e-9)

        // Onset frames (±1 frame).
        var isOnset = [Bool](repeating: false, count: frames)
        for time in onsets {
            let centre = Int((time / hop).rounded())
            for t in max(0, centre - 1)...min(frames - 1, max(0, centre + 1)) { isOnset[t] = true }
        }

        // Emission costs: −log of a softmax-like distribution over {silence, notes}.
        let states = notes + 1 // state 0 = silence
        let gamma = p.contrast
        let silenceWeight = pow(p.threshold, gamma)
        var emission = [Double](repeating: 0, count: frames * states)
        for t in 0..<frames {
            var total = silenceWeight
            let base = t * notes
            for n in 0..<notes {
                total += pow(Double(salience.values[base + n] / reference), gamma)
            }
            emission[t * states] = -log(silenceWeight / total)
            for n in 0..<notes {
                let w = pow(Double(salience.values[base + n] / reference), gamma)
                emission[t * states + n + 1] = -log(max(w, 1e-12) / total)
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
            let midi = Int(salience.binMidi[segment.state - 1])
            var start = Double(segment.start) * hop
            let end = Double(segment.end) * hop
            start = snap(start, to: sortedOnsets, within: p.onsetSnap)
            let inner = sortedOnsets.filter { $0 > start + p.minimumDuration && $0 < end - p.minimumDuration }
            var boundaries = [start] + inner + [end]
            boundaries = boundaries.sorted()
            for i in 0..<(boundaries.count - 1) {
                let s = boundaries[i], e = boundaries[i + 1]
                guard e - s >= p.minimumDuration else { continue }
                let (confidence, velocity) = strength(of: segment.state - 1, from: s, to: e, in: salience, reference: reference)
                result.append(Note(midi: midi, start: s, end: e, confidence: confidence, velocity: velocity))
            }
        }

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
