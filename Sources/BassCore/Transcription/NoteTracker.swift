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
        /// 0…1. How much detected chords favour their root/bass (and chord tones) as bass notes.
        public var chordGuidance: Double = 1.0
        /// Pitch votes inside a note decay with time since its attack (seconds; 0 = uniform). Early
        /// frames identify the octave best; later ones get smeared by long low-frequency windows.
        public var voteDecay: Double = 0.25
        /// Sub-octave doubling (a sine an octave under the bass, common in modern mixes) makes notes
        /// read an octave low. A low note whose 3rd harmonic is more than this many dB below its
        /// octave has no real odd harmonics, so it's moved up an octave. nil disables.
        public var subOctaveThreshold: Double? = -20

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
    ///   - chords: detected chords, used to favour chord roots and tones.
    ///   - spectrogram: the CQT the salience came from, used for the sub-octave check.
    public func track(salience: PitchSpectrogram, onsets: [Double], chords: [ChordLabel] = [], spectrogram: PitchSpectrogram? = nil) -> [Note] {
        let notes = trackNotes(salience: salience, onsets: onsets, chords: chords)
        guard let spectrogram, let threshold = parameters.subOctaveThreshold else { return notes }
        return Self.correctSubOctaves(notes, spectrogram: spectrogram, threshold: threshold, highestNote: parameters.highestNote)
    }

    /// Moves notes up an octave when they are really a sub-octave doubling (see `subOctaveThreshold`).
    static func correctSubOctaves(_ notes: [Note], spectrogram: PitchSpectrogram, threshold: Double, highestNote: Int) -> [Note] {
        guard let lowest = spectrogram.binMidi.first, let highest = spectrogram.binMidi.last, spectrogram.binCount > 1 else { return notes }
        let binsPerSemitone = Double(spectrogram.binCount - 1) / (highest - lowest)
        func meanMagnitude(_ midi: Double, _ first: Int, _ last: Int) -> Double {
            let bin = Int(((midi - lowest) * binsPerSemitone).rounded())
            guard bin >= 0, bin < spectrogram.binCount else { return 0 }
            var sum = 0.0
            for t in first...last { sum += Double(spectrogram.value(frame: t, bin: bin)) }
            return sum / Double(last - first + 1)
        }
        return notes.map { note in
            var note = note
            let third = Double(note.midi) + 19.02
            // Only where the 3rd harmonic is still well inside the analysed band (and the low-pass).
            guard note.midi + 12 <= highestNote, third <= highest - 2, Pitch.frequency(midi: third) <= 300 else { return note }
            let first = spectrogram.frameIndex(at: note.start + 0.03)
            let last = max(first, spectrogram.frameIndex(at: note.end) - 1)
            let fundamental = meanMagnitude(Double(note.midi), first, last)
            let octave = meanMagnitude(Double(note.midi) + 12, first, last)
            let odd = meanMagnitude(third, first, last)
            let upperHarmonic = meanMagnitude(Double(note.midi) + 24, first, last)
            guard octave > 0, fundamental > 0 else { return note }
            // A doubling has (1) no real odd harmonics, (2) a strong octave above it and (3) that
            // octave has overtones of its own — it's the actual bass note. A genuine low note with a
            // mellow tone fails (2); a plain two-partial tone fails (3).
            let oddToOctave = 20 * log10(max(odd, 1e-12) / octave)
            let octaveToFundamental = 20 * log10(octave / fundamental)
            let upperToOctave = 20 * log10(max(upperHarmonic, 1e-12) / octave)
            if oddToOctave < threshold, octaveToFundamental > -12, upperToOctave > -20 {
                note.midi += 12
                note.position = nil
                note.isPositionLocked = false
            }
            return note
        }
    }

    func trackNotes(salience: PitchSpectrogram, onsets: [Double], chords: [ChordLabel]) -> [Note] {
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
        let rootBoost = 1 + 0.5 * p.chordGuidance, toneBoost = 1 + 0.2 * p.chordGuidance
        var chordIndex = 0
        for t in 0..<frames {
            let base = t * notes
            let time = Double(t) * hop
            while chordIndex + 1 < chords.count && chords[chordIndex + 1].start <= time { chordIndex += 1 }
            let chord: ChordLabel? = chords.isEmpty || chords[chordIndex].start > time || chords[chordIndex].isNoChord ? nil : chords[chordIndex]
            let tones = chord?.pitchClasses ?? []
            var strongest: Float = 0
            for n in 0..<notes {
                let value = smoothed[base + n]
                strongest = max(strongest, value)
                weights[n] = pow(Double(value / reference), gamma) * prior[n]
                if let chord, p.chordGuidance > 0 {
                    let pc = allowedMidi[n] % 12
                    if pc == chord.root || pc == chord.bass { weights[n] *= rootBoost } else if tones.contains(pc) { weights[n] *= toneBoost }
                }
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

        return Self.notesByOnsetIntervals(
            segments: segments.map { segment in
                let s = Double(segment.start) * hop, e = Double(segment.end) * hop
                let bin = allowed[segment.state - 1]
                let (confidence, velocity) = strength(of: bin, from: s, to: e, in: salience, reference: reference)
                return VoicedSegment(midi: allowedMidi[segment.state - 1], start: s, end: e, confidence: confidence, velocity: velocity)
            },
            onsets: onsets.sorted(),
            parameters: p
        )
    }

    /// A run of frames the Viterbi path assigned to one pitch.
    struct VoicedSegment {
        var midi: Int
        var start: Double
        var end: Double
        var confidence: Float
        var velocity: Float
        var duration: Double { end - start }
    }

    /// Onset-interval voting. Each interval between attacks becomes (at most) one note whose pitch has
    /// the most salience-weighted time in it — ignoring the attack itself, where kick drums and pick
    /// noise briefly smear the pitch. Inside an interval, a gap in the winning pitch still splits a
    /// repeated note (missed onset), and a long, strong *different* pitch becomes its own note
    /// (hammer-ons, slides) — but octave/semitone "ghosts" of the winner never do.
    static func notesByOnsetIntervals(segments: [VoicedSegment], onsets: [Double], parameters p: Parameters) -> [Note] {
        guard !segments.isEmpty else { return [] }
        let attackZone = 0.03
        let minimumStrength = p.minimumStrength
        let end = segments.map(\.end).max() ?? 0

        // Boundaries: onsets, plus starts of segments that follow silence with no onset nearby.
        var boundaries = onsets
        for (i, segment) in segments.enumerated() {
            let afterSilence = i == 0 || segment.start - segments[i - 1].end > 0.04
            let nearOnset = onsets.contains { abs($0 - segment.start) <= p.onsetSnap }
            if afterSilence && !nearOnset { boundaries.append(segment.start) }
        }
        boundaries = boundaries.filter { $0 < end }.sorted()
        var deduplicated: [Double] = []
        for b in boundaries where deduplicated.last.map({ b - $0 >= p.minimumDuration }) ?? true {
            deduplicated.append(b)
        }
        boundaries = deduplicated + [end]

        func isGhost(_ midi: Int, of winner: Int, duration: Double) -> Bool {
            let interval = abs(midi - winner)
            return interval == 0 || interval == 12 || interval == 24 || (interval == 1 && duration < 0.2)
        }

        var notes: [Note] = []
        for i in 0..<(boundaries.count - 1) {
            let lo = boundaries[i], hi = boundaries[i + 1]
            // Overlapping pieces of segments, clipped to the interval minus the attack zone.
            let pieces: [VoicedSegment] = segments.compactMap { segment in
                let s = max(segment.start, lo + attackZone), e = min(segment.end, hi)
                guard e > s else { return nil }
                var piece = segment
                piece.start = s
                piece.end = e
                return piece
            }
            guard !pieces.isEmpty else { continue }
            var votes: [Int: Double] = [:]
            for piece in pieces {
                var weight = piece.duration * Double(piece.velocity)
                if p.voteDecay > 0 {
                    // ∫ exp(−(t − lo)/τ) dt over the piece, normalised per second.
                    let a = (piece.start - lo) / p.voteDecay, b = (piece.end - lo) / p.voteDecay
                    weight = Double(piece.velocity) * p.voteDecay * (exp(-a) - exp(-b))
                }
                votes[piece.midi, default: 0] += weight
            }
            guard let winner = votes.max(by: { $0.value < $1.value })?.key else { continue }
            let winning = pieces.filter { $0.midi == winner }
            let covered = winning.reduce(0) { $0 + $1.duration }
            let peak = winning.map(\.velocity).max() ?? 0
            let confidence = winning.map(\.confidence).max() ?? 0

            // Note span: from the boundary (an attack) to where the winning pitch ends in this interval.
            var noteStart = lo
            if !onsets.contains(where: { abs($0 - lo) < 1e-9 }), let first = winning.first { noteStart = min(lo, first.start) }
            let noteEnd = max(winning.map(\.end).max() ?? hi, noteStart + p.minimumDuration)
            guard Double(peak) * min(1, (noteEnd - noteStart) / 0.25) >= minimumStrength,
                  covered >= p.minimumDuration * 0.75
            else { continue }

            // Split points: re-attacks of the winner after a gap (missed onset) and legato note changes.
            var splits: [(time: Double, midi: Int, velocity: Float, confidence: Float)] = []
            for (k, piece) in winning.enumerated() where k > 0 {
                if piece.start - winning[k - 1].end >= 0.04, piece.duration >= 0.08 {
                    splits.append((piece.start, winner, piece.velocity, piece.confidence))
                }
            }
            for piece in pieces where !isGhost(piece.midi, of: winner, duration: piece.duration) {
                if piece.duration >= 0.1, piece.velocity >= 0.5, piece.start - lo >= 0.06 {
                    splits.append((piece.start, piece.midi, piece.velocity, piece.confidence))
                }
            }
            splits.sort { $0.time < $1.time }

            var current = (start: noteStart, midi: winner, velocity: peak, confidence: confidence)
            for split in splits where split.time - current.start >= p.minimumDuration {
                notes.append(Note(midi: current.midi, start: current.start, end: split.time, confidence: current.confidence, velocity: current.velocity))
                current = (split.time, split.midi, split.velocity, split.confidence)
            }
            let currentEnd = current.midi == winner ? noteEnd : (pieces.filter { $0.midi == current.midi }.map(\.end).max() ?? noteEnd)
            notes.append(Note(midi: current.midi, start: current.start, end: max(currentEnd, current.start + p.minimumDuration), confidence: current.confidence, velocity: current.velocity))
        }

        // Monophonic: trim overlaps.
        notes.sort { $0.start < $1.start }
        for k in notes.indices.dropLast() where notes[k].end > notes[k + 1].start {
            notes[k].end = max(notes[k + 1].start, notes[k].start + 0.01)
        }
        return notes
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
