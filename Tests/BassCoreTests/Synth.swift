import Foundation
@testable import BassCore

/// Deterministic synthetic test signals.
enum Synth {
    static func sine(frequency: Double, amplitude: Float = 0.5, duration: Double, sampleRate: Double) -> [Float] {
        let n = Int(duration * sampleRate)
        return (0..<n).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / sampleRate)) }
    }

    /// A sustained tone with explicit partial amplitudes (index 0 = fundamental).
    static func harmonicTone(midi: Int, partials: [Float], duration: Double, sampleRate: Double) -> [Float] {
        let f0 = Pitch.frequency(midi: midi)
        let n = Int(duration * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for (index, amplitude) in partials.enumerated() {
            let f = f0 * Double(index + 1)
            for i in 0..<n {
                out[i] += amplitude * Float(sin(2 * .pi * f * Double(i) / sampleRate))
            }
        }
        return out
    }

    struct BassNote {
        var midi: Int
        var start: Double
        var end: Double
    }

    /// Plucked bass: fast attack, exponential decay, strong 2nd harmonic (like a real bass guitar).
    static func pluckedBassline(
        _ notes: [BassNote],
        sampleRate: Double,
        tail: Double = 0.5,
        partials: [Float] = [0.8, 1.0, 0.55, 0.35, 0.22, 0.12, 0.08]
    ) -> [Float] {
        let total = (notes.map(\.end).max() ?? 0) + tail
        var out = [Float](repeating: 0, count: Int(total * sampleRate))
        for note in notes {
            let f0 = Pitch.frequency(midi: note.midi)
            let i0 = Int(note.start * sampleRate)
            let i1 = min(out.count, Int(note.end * sampleRate))
            let release = 0.01 * sampleRate
            for i in i0..<i1 {
                let t = Double(i - i0) / sampleRate
                let env = min(1, t / 0.004) * exp(-t * 2.2) * min(1, Double(i1 - i) / release)
                var s = 0.0
                for (h, a) in partials.enumerated() {
                    let harmonic = Double(h + 1)
                    s += Double(a) * exp(-t * harmonic * 0.9) * sin(2 * .pi * f0 * harmonic * t)
                }
                out[i] += Float(0.2 * env * s)
            }
        }
        return out
    }

    /// Short decaying noise bursts on every beat (a metronome / hi-hat-like click track).
    static func clickTrack(bpm: Double, duration: Double, sampleRate: Double, offset: Double = 0.1) -> [Float] {
        var out = [Float](repeating: 0, count: Int(duration * sampleRate))
        var generator = SplitMix64(seed: 42)
        var t = offset
        while t < duration {
            let i0 = Int(t * sampleRate)
            for i in i0..<min(out.count, i0 + Int(0.03 * sampleRate)) {
                let decay = exp(-Double(i - i0) / sampleRate * 120)
                out[i] += Float(decay) * (Float(generator.nextUnit()) * 2 - 1) * 0.6
            }
            t += 60 / bpm
        }
        return out
    }

    /// A walking line used by several tests (onsets every 8th note at 120 BPM, with repeats).
    static let testLine: [BassNote] = {
        let pitches = [28, 28, 31, 33, 35, 36, 38, 40, 43, 40, 38, 36, 33, 33, 31, 28]
        let eighth = 0.25
        return pitches.enumerated().map { index, midi in
            BassNote(midi: midi, start: 0.5 + Double(index) * eighth, end: 0.5 + Double(index) * eighth + eighth * 0.9)
        }
    }()
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
