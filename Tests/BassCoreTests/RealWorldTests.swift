import Foundation
import Testing
@testable import BassCore

/// Behaviour learnt from real recordings (Lake Street Dive "Hypotheticals", Rachel Purcell "Keep Going"),
/// reproduced with synthetic signals so it stays covered without the copyrighted audio.
@Suite("Real-world behaviour")
struct RealWorldTests {
    // MARK: Stem separation chunking

    /// Identity "model": puts the input into the bass stem, everything else silent.
    struct PassThroughModel: StemModel {
        let segmentLength = 4_000
        let stemCount = 4
        func predict(_ chunk: [Float]) throws -> [Float] {
            var out = [Float](repeating: 0, count: 2 * stemCount * segmentLength)
            for c in 0..<2 {
                for i in 0..<segmentLength {
                    out[(Stem.bass.rawValue * 2 + c) * segmentLength + i] = chunk[c * segmentLength + i]
                }
            }
            return out
        }
    }

    @Test func separatorOverlapAddReconstructsTheSignal() throws {
        let left = Synth.sine(frequency: 110, amplitude: 0.5, duration: 1, sampleRate: 22_050)
        let right = Synth.sine(frequency: 55, amplitude: 0.3, duration: 1, sampleRate: 22_050)
        let stems = try StemSeparator.separate(stereo: [left, right], sampleRate: 22_050, model: PassThroughModel())
        #expect(stems.frameCount == left.count)
        let maxError = zip(stems.bass[0], left).map { abs($0 - $1) }.max() ?? 1
        #expect(maxError < 1e-3, "max error \(maxError)")
        // Nothing leaks into "without bass" except the mix's DC offset (≈ 0 here).
        #expect((stems.withoutBass[0].map(abs).max() ?? 1) < 1e-3)
    }

    // MARK: Tempo with steady 8th-note hats

    @Test func eighthNoteHatsDoNotFoolTheTempo() throws {
        // 164 BPM: kick on 1 and 3, snare on 2 and 4, hats on every 8th — the ACF is equally high at
        // 2, 3 and 4 eighths; meter must pick 2 (164), not 3 (109).
        let rate = 22_050.0, bpm = 164.0, beat = 60 / bpm
        var drums = [Float](repeating: 0, count: Int(20 * rate))
        var rng = SplitMix64(seed: 3)
        for k in 0..<Int(19 / (beat / 2)) {
            let i0 = Int((0.2 + Double(k) * beat / 2) * rate)
            for i in i0..<min(drums.count, i0 + Int(0.08 * rate)) {
                let t = Double(i - i0) / rate
                var v = 0.25 * exp(-t * 60) * (rng.nextUnit() * 2 - 1) // hat
                if k % 4 == 0 { v += 0.8 * exp(-t * 25) * sin(2 * .pi * 55 * t) } // kick
                if k % 4 == 2 { v += 0.5 * exp(-t * 30) * (rng.nextUnit() * 2 - 1) } // snare
                drums[i] += Float(v)
            }
        }
        let envelope = OnsetDetector.spectralFlux(drums, sampleRate: rate, windowSize: 1024)
        let estimate = try #require(TempoEstimator.estimate(envelope))
        // Half-time (82) is a legitimate reading of a backbeat; the 3:2 error (109) is not.
        #expect(abs(estimate.bpm - 164) <= 1 || abs(estimate.bpm - 82) <= 1, "estimated \(estimate.bpm)")
        #expect(abs(estimate.bpm - 109.3) > 3)
    }

    // MARK: Sub-octave doubling

    func analyse(_ samples: [Float], rate: Double) throws -> [Note] {
        var settings = AnalysisSettings()
        settings.detectChords = false
        return try AnalysisPipeline.analyze(audio: MonoAudio(samples: samples, sampleRate: rate), settings: settings).notes
    }

    @Test func subOctaveDoublingIsReadAtTheBassOctave() throws {
        let rate = 22_050.0
        let line: [Synth.BassNote] = [.init(midi: 42, start: 0.5, end: 1.3), .init(midi: 41, start: 1.5, end: 2.3), .init(midi: 40, start: 2.5, end: 3.3)]
        var mix = Synth.pluckedBassline(line, sampleRate: rate, tail: 0.6)
        // A pure sine an octave below each note, louder than the bass (a sub synth / octaver).
        for note in line {
            let f = Pitch.frequency(midi: note.midi - 12)
            for i in Int(note.start * rate)..<min(mix.count, Int(note.end * rate)) {
                let t = Double(i) / rate - note.start
                mix[i] += Float(0.35 * min(1, t / 0.01) * exp(-t * 1.5) * sin(2 * .pi * f * t))
            }
        }
        let notes = try analyse(mix, rate: rate)
        #expect(notes.map(\.midi) == [42, 41, 40], "\(notes.map { Pitch.name(midi: $0.midi) })")
    }

    @Test func genuineLowNotesStayLow() throws {
        let rate = 22_050.0
        let line: [Synth.BassNote] = [.init(midi: 30, start: 0.5, end: 1.3), .init(midi: 29, start: 1.5, end: 2.3), .init(midi: 28, start: 2.5, end: 3.3)]
        let notes = try analyse(Synth.pluckedBassline(line, sampleRate: rate, tail: 0.6), rate: rate)
        #expect(notes.map(\.midi) == [30, 29, 28])
    }

    // MARK: Fingering

    @Test func preferEAStringsPlaysTheRiffInPosition() {
        // Opening of the Hypotheticals riff: F#2 C#2 D#2 F#2 — published as A9 E9 E11 A9.
        let eighth = 60 / 164.0 / 2
        let notes = [42, 37, 39, 42].enumerated().map { i, midi in
            Note(midi: midi, start: Double(i + 5) * eighth, end: Double(i + 5) * eighth + eighth * 0.9)
        }
        let positions = FretAssigner(style: .thickStrings).assign(notes).map(\.position)
        #expect(positions == [
            FretPosition(string: 1, fret: 9), FretPosition(string: 0, fret: 9),
            FretPosition(string: 0, fret: 11), FretPosition(string: 1, fret: 9),
        ])
        // Lowest frets keeps the old behaviour (D4 for F#2).
        #expect(FretAssigner(style: .lowestFrets).assign(notes)[0].position == FretPosition(string: 2, fret: 4))
    }

    // MARK: Chords

    @Test func detectsTriadsAndAnticipatedBarLines() throws {
        // C – Am – F – G, one bar each at 120 BPM (pads with harmonics), plus a root bass.
        let rate = 22_050.0, bar = 2.0
        let chords: [[Int]] = [[60, 64, 67], [57, 60, 64], [53, 57, 60], [55, 59, 62]]
        let roots = [36, 45, 41, 43]
        var audio = [Float](repeating: 0, count: Int(Double(chords.count) * 2 * bar * rate))
        for repeatIndex in 0..<2 {
            for (k, chord) in chords.enumerated() {
                let start = Double(repeatIndex * chords.count + k) * bar
                for midi in chord + [roots[k]] {
                    let tone = Synth.harmonicTone(midi: midi, partials: [0.3, 0.15, 0.1, 0.05], duration: bar, sampleRate: rate)
                    let i0 = Int(start * rate)
                    for i in 0..<tone.count where i0 + i < audio.count { audio[i0 + i] += tone[i] }
                }
            }
        }
        let chroma = ChordEstimator.chroma(of: MonoAudio(samples: audio, sampleRate: rate))
        let beats = stride(from: 0.0, to: Double(audio.count) / rate, by: 0.5).map { $0 }
        let labels = ChordEstimator().estimate(chroma: chroma, beats: beats, duration: Double(audio.count) / rate)
        let names = ChordLabel.forDisplay(labels, minimumDuration: 0.5).map(\.name)
        #expect(names == ["C", "Am", "F", "G", "C", "Am", "F", "G"], "\(names)")

        // Changes pushed an 8th early ("4+") still mark beat 1.
        let pushed = (0..<12).map { ChordLabel(start: Double($0) * 2 - 0.25, end: Double($0 + 1) * 2 - 0.25, root: $0 % 12) }
        let phase = ChordEstimator.downbeatPhase(chords: pushed, beats: beats + beats.map { $0 + 16 }, beatsPerBar: 4)
        #expect(phase?.phase == 0)
    }
}
