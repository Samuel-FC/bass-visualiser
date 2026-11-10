import Foundation
@testable import BassCore

/// A pop-style mix with known bass truth, built to reproduce the failure modes seen on real songs:
/// loud kick drums in the bass register, a vocal melody and keys chords below the 350 Hz cut-off,
/// and a vocal that keeps singing while the bass rests.
enum RealisticMix {
    static let bpm = 100.0
    static var beat: Double { 60 / bpm }

    /// A second, unseen arrangement used to check the tuning generalises: 116 BPM pumping 8ths in
    /// F#/B, four-on-the-floor kick, darker synth-like bass (weak upper partials), louder vocal.
    enum Pumping {
        static let bpm = 116.0
        static var beat: Double { 60 / bpm }
        static let bassTruth: [Synth.BassNote] = {
            let eighth = beat / 2
            // F#1 ×8, D2 ×8, A1 ×8, E1 ×6 + rest, then a fill B1 C#2 D2 E2.
            var pitches: [Int?] = Array(repeating: 30, count: 8) + Array(repeating: 38, count: 8) + Array(repeating: 33, count: 8)
            pitches += Array(repeating: 28, count: 6) + [nil, nil] + [35, 37, 38, 40, 42, 40, 38, 37]
            var notes: [Synth.BassNote] = []
            for (i, midi) in pitches.enumerated() {
                guard let midi else { continue }
                let start = 0.5 + Double(i) * eighth
                notes.append(.init(midi: midi, start: start, end: start + eighth * 0.8))
            }
            return notes
        }()
        static var duration: Double { 0.5 + 40 * beat / 2 + 1.0 }

        static func render(sampleRate: Double) -> [Float] {
            let n = Int(duration * sampleRate)
            var mix = [Float](repeating: 0, count: n)
            func add(_ part: [Float], gain: Float) {
                for i in 0..<min(n, part.count) { mix[i] += gain * part[i] }
            }
            add(Synth.pluckedBassline(bassTruth, sampleRate: sampleRate, tail: 1, partials: [1.0, 0.5, 0.2, 0.08]), gain: 1.0)
            add(RealisticMix.drums(sampleRate: sampleRate, count: n, beat: beat, kickEvery: 2, length: duration), gain: 1.1)
            add(RealisticMix.vocal(sampleRate: sampleRate, count: n, beat: beat, length: duration, transpose: 1), gain: 1.4)
            add(RealisticMix.keys(sampleRate: sampleRate, count: n, beat: beat), gain: 1.0)
            return mix
        }
    }

    /// 6 bars of bass: 8ths, quarters, a rest, repeated notes, mostly E1…C3 with one A2/D3 reach.
    static let bassTruth: [Synth.BassNote] = {
        let eighth = 60 / bpm / 2
        // (midi or nil for rest, length in 8ths)
        let pattern: [(Int?, Int)] = [
            (28, 2), (28, 1), (31, 1), (33, 2), (35, 2),           // bar 1
            (36, 2), (36, 1), (43, 1), (40, 2), (38, 2),           // bar 2
            (33, 1), (33, 1), (33, 2), (nil, 2), (45, 1), (43, 1), // bar 3 (rest + reach up)
            (41, 2), (40, 2), (38, 2), (36, 2),                    // bar 4
            (31, 2), (31, 1), (35, 1), (38, 2), (50, 2),           // bar 5
            (28, 4), (nil, 2), (28, 1), (31, 1),                   // bar 6
        ]
        var notes: [Synth.BassNote] = []
        var t = 0.5
        for (midi, length) in pattern {
            if let midi {
                notes.append(.init(midi: midi, start: t, end: t + Double(length) * eighth * 0.9))
            }
            t += Double(length) * eighth
        }
        return notes
    }()

    static var duration: Double { 0.5 + 6 * 4 * beat + 1.0 }

    static func render(sampleRate: Double) -> [Float] {
        let n = Int(duration * sampleRate)
        var mix = [Float](repeating: 0, count: n)
        func add(_ part: [Float], gain: Float) {
            for i in 0..<min(n, part.count) { mix[i] += gain * part[i] }
        }
        add(Synth.pluckedBassline(bassTruth, sampleRate: sampleRate, tail: 1), gain: 1.0)
        add(drums(sampleRate: sampleRate, count: n, beat: beat, kickEvery: 4, length: duration), gain: 1.0)
        add(vocal(sampleRate: sampleRate, count: n, beat: beat, length: duration, transpose: 0), gain: 1.0)
        add(keys(sampleRate: sampleRate, count: n, beat: beat), gain: 1.0)
        return mix
    }

    /// Kick every `kickEvery` 8ths (4 = on 1 and 3, 2 = every beat; pitch-swept sine 120 → 45 Hz,
    /// loud), snare on 2 and 4, hats on 8ths.
    static func drums(sampleRate: Double, count n: Int, beat: Double, kickEvery: Int, length duration: Double) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        var rng = SplitMix64(seed: 7)
        let eighths = Int((duration - 0.5) / (beat / 2))
        for k in 0..<eighths {
            let start = 0.5 + Double(k) * beat / 2
            let i0 = Int(start * sampleRate)
            let isKick = k % kickEvery == 0
            let isSnare = k % 4 == 2
            let length = Int((isKick ? 0.35 : 0.15) * sampleRate)
            var phase = 0.0
            for i in i0..<min(n, i0 + length) {
                let t = Double(i - i0) / sampleRate
                var v = 0.0
                if isKick {
                    let f = 45 + 75 * exp(-t * 25)
                    phase += 2 * .pi * f / sampleRate
                    v += 0.55 * exp(-t * 9) * sin(phase)
                }
                if isSnare {
                    v += 0.18 * exp(-t * 22) * (rng.nextUnit() * 2 - 1) + 0.12 * exp(-t * 30) * sin(2 * .pi * 185 * t)
                }
                v += 0.04 * exp(-t * 70) * (rng.nextUnit() * 2 - 1) // hat
                out[i] += Float(v)
            }
        }
        return out
    }

    /// A vocal-like melody (bright harmonic tone with vibrato) in A3…A4, louder than the bass in the
    /// 200–330 Hz band. It sings through the bass rests too.
    static func vocal(sampleRate: Double, count n: Int, beat: Double, length duration: Double, transpose: Int) -> [Float] {
        let phrase: [(Int, Double)] = [ // (midi, beats)
            (57, 1), (59, 1), (60, 2), (62, 1.5), (60, 0.5), (59, 2),
            (64, 1), (62, 1), (60, 2), (57, 3), (0, 1),
            (60, 1), (62, 1), (64, 2), (65, 1), (64, 1), (62, 2),
        ]
        var out = [Float](repeating: 0, count: n)
        var t0 = 0.5 + beat * 0.5
        var phase = 0.0
        while t0 < duration - 1 {
            for (midi, beats) in phrase {
                let length = beats * beat
                defer { t0 += length }
                guard midi > 0 else { continue }
                let f0 = Pitch.frequency(midi: midi + transpose)
                let i0 = Int(t0 * sampleRate), i1 = min(n, Int((t0 + length * 0.95) * sampleRate))
                guard i0 < i1 else { continue }
                for i in i0..<i1 {
                    let t = Double(i - i0) / sampleRate
                    let vibrato = 1 + 0.012 * sin(2 * .pi * 5.5 * t) * min(1, t / 0.3)
                    phase += 2 * .pi * f0 * vibrato / sampleRate
                    let env = min(1, t / 0.04) * min(1, Double(i1 - i) / (0.05 * sampleRate))
                    var s = 0.0
                    for h in 1...8 { s += sin(Double(h) * phase) / Double(h) }
                    out[i] += Float(0.16 * env * s)
                }
            }
        }
        return out
    }

    /// Sustained keys triads, one per bar, spanning C3…G4.
    static func keys(sampleRate: Double, count n: Int, beat: Double) -> [Float] {
        let chords: [[Int]] = [[52, 55, 59], [48, 52, 55], [57, 60, 64], [53, 57, 60], [55, 59, 62], [52, 55, 59]]
        var out = [Float](repeating: 0, count: n)
        for (bar, chord) in chords.enumerated() {
            let start = 0.5 + Double(bar) * 4 * beat
            let i0 = Int(start * sampleRate), i1 = min(n, Int((start + 4 * beat) * sampleRate))
            for midi in chord {
                let f = Pitch.frequency(midi: midi)
                for i in i0..<i1 {
                    let t = Double(i - i0) / sampleRate
                    let env = min(1, t / 0.08) * (0.6 + 0.4 * exp(-t * 1.5)) * min(1, Double(i1 - i) / (0.05 * sampleRate))
                    out[i] += Float(0.05 * env * (sin(2 * .pi * f * t) + 0.3 * sin(4 * .pi * f * t)))
                }
            }
        }
        return out
    }
}

/// Note-level precision / recall (pitch exact, onset within tolerance, one-to-one matching).
struct NoteScore: CustomStringConvertible {
    var truePositives: Int
    var detected: Int
    var truth: Int

    var precision: Double { detected == 0 ? 0 : Double(truePositives) / Double(detected) }
    var recall: Double { truth == 0 ? 0 : Double(truePositives) / Double(truth) }
    var f1: Double { precision + recall == 0 ? 0 : 2 * precision * recall / (precision + recall) }
    var fragmentation: Double { truth == 0 ? 0 : Double(detected) / Double(truth) }

    var description: String {
        String(format: "P %.2f  R %.2f  F1 %.2f  (detected %d / truth %d, frag %.2f)", precision, recall, f1, detected, truth, fragmentation)
    }

    static func score(_ detected: [Note], truth: [Synth.BassNote], tolerance: Double = 0.05) -> NoteScore {
        var used = Set<Int>()
        var hits = 0
        for note in truth {
            let candidates = detected.indices.filter {
                !used.contains($0) && detected[$0].midi == note.midi && abs(detected[$0].start - note.start) <= tolerance
            }
            if let best = candidates.min(by: { abs(detected[$0].start - note.start) < abs(detected[$1].start - note.start) }) {
                used.insert(best)
                hits += 1
            }
        }
        return NoteScore(truePositives: hits, detected: detected.count, truth: truth.count)
    }
}
