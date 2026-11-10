import Testing
@testable import BassCore

@Suite("Fret assignment")
struct FretAssignerTests {
    let assigner = FretAssigner()

    func notes(_ midis: [Int], spacing: Double = 0.25) -> [Note] {
        midis.enumerated().map { i, m in Note(midi: m, start: Double(i) * spacing, end: Double(i) * spacing + spacing * 0.9) }
    }

    func positions(_ midis: [Int]) -> [FretPosition?] {
        assigner.assign(notes(midis)).map(\.position)
    }

    @Test func openStrings() {
        #expect(positions([28, 33, 38, 43]) == [
            FretPosition(string: 0, fret: 0), FretPosition(string: 1, fret: 0),
            FretPosition(string: 2, fret: 0), FretPosition(string: 3, fret: 0),
        ])
    }

    @Test func prefersLowPosition() {
        // A2 can be E17, A12, D7 or G2.
        #expect(positions([45]) == [FretPosition(string: 3, fret: 2)])
    }

    @Test func staysAtOrBelowTwelveWhenPossible() {
        // Everything from E1 to G3 has a position at fret ≤ 12.
        let line = Array(28...55) + Array((28...55).reversed()) + [55, 28, 50, 31, 47]
        for position in positions(line) {
            #expect((position?.fret ?? 99) <= 12)
        }
    }

    @Test func minimisesShifts() {
        // E2 F2 E2: D2 D3 D2 rather than jumping strings or up the neck.
        #expect(positions([40, 41, 40]) == [
            FretPosition(string: 2, fret: 2), FretPosition(string: 2, fret: 3), FretPosition(string: 2, fret: 2),
        ])
        // C3 D3 E3 run on the G string (frets 5, 7, 9).
        let run = positions([48, 50, 52])
        #expect(run.allSatisfy { $0?.string == 3 })
    }

    @Test func boxPatternStaysInPosition() {
        // G major-ish line around 3rd position: G1 B1 D2 G2 — E3, A2, D0/A5, D5/G0…
        let result = positions([31, 35, 38, 43, 38, 35, 31])
        let frets = result.compactMap { $0?.fret }.filter { $0 > 0 }
        #expect((frets.max() ?? 0) - (frets.min() ?? 0) <= 3, "\(result)")
    }

    @Test func lockedPositionIsKept() {
        var input = notes([40, 41, 43])
        input[0].position = FretPosition(string: 0, fret: 12)
        input[0].isPositionLocked = true
        let result = assigner.assign(input)
        #expect(result[0].position == FretPosition(string: 0, fret: 12))
        #expect(result.allSatisfy { $0.position != nil })
    }

    @Test func unplayableNoteHasNoPosition() {
        #expect(positions([20])[0] == nil)
    }
}

@Suite("End-to-end transcription")
struct TranscriptionTests {
    /// A riff with repeated notes, octave jumps, a rest and a high note, at 120 BPM.
    static let riff: [Synth.BassNote] = {
        let eighth = 0.25
        let pattern: [(midi: Int?, length: Int)] = [
            (28, 1), (28, 1), (40, 1), (28, 1), (31, 1), (33, 2), (nil, 1),
            (33, 1), (33, 1), (45, 1), (36, 1), (38, 2), (43, 1), (41, 1),
            (40, 2), (38, 1), (36, 1), (35, 1), (33, 1), (31, 1), (30, 1),
        ]
        var notes: [Synth.BassNote] = []
        var t = 0.5
        for step in pattern {
            if let midi = step.midi {
                notes.append(.init(midi: midi, start: t, end: t + Double(step.length) * eighth * 0.92))
            }
            t += Double(step.length) * eighth
        }
        return notes
    }()

    static func mix(sampleRate: Double) -> [Float] {
        var signal = Synth.pluckedBassline(riff, sampleRate: sampleRate, tail: 1)
        // Hi-hat clicks on 8ths and a quiet high pad (should be removed by the low-pass).
        let clicks = Synth.clickTrack(bpm: 240, duration: Double(signal.count) / sampleRate, sampleRate: sampleRate, offset: 0.5)
        let pad = Synth.harmonicTone(midi: 76, partials: [0.05], duration: Double(signal.count) / sampleRate, sampleRate: sampleRate)
        for i in signal.indices {
            signal[i] += 0.15 * clicks[i] + pad[i]
        }
        return signal
    }

    @Test func transcribesSyntheticRiff() throws {
        let rate = 44_100.0
        let audio = MonoAudio(samples: Self.mix(sampleRate: rate), sampleRate: rate)
        let result = try AnalysisPipeline.analyze(audio: audio)
        let detected = result.notes

        var correct = 0
        var onsetErrors: [Double] = []
        for truth in Self.riff {
            if let match = detected.min(by: { abs($0.start - truth.start) < abs($1.start - truth.start) }),
               abs(match.start - truth.start) < 0.06, match.midi == truth.midi {
                correct += 1
                onsetErrors.append(abs(match.start - truth.start))
            }
        }
        let accuracy = Double(correct) / Double(Self.riff.count)
        let meanOnsetError = onsetErrors.reduce(0, +) / Double(max(onsetErrors.count, 1))
        let summary = detected.map { "\(Pitch.name(midi: $0.midi))@\(String(format: "%.2f", $0.start))" }.joined(separator: " ")
        #expect(accuracy >= 0.9, "accuracy \(accuracy): \(summary)")
        #expect(meanOnsetError <= 0.03, "mean onset error \(meanOnsetError)")
        #expect(detected.count <= Self.riff.count + 2, "too many notes: \(summary)")
        #expect(detected.allSatisfy { $0.position != nil })
        // Tempo from 8th-note hats + bass: 120 BPM (or its double).
        let bpm = try #require(result.tempo?.bpm)
        #expect(abs(bpm - 120) <= 1 || abs(bpm - 240) <= 2, "bpm \(bpm)")
        // Bar 1 starts on the first note (0.5 s), not half a beat off.
        #expect(abs(result.grid.downbeat - 0.5) < 0.03, "downbeat \(result.grid.downbeat)")
    }

    @Test func downbeatJitterAtStartIsClamped() {
        // Beat phase estimated 4 ms late; first note at 0 → bar 1 at 0, not one bar later.
        let tempo = TempoEstimate(bpm: 112, beatOffset: 60 / 112 - 0.004, confidence: 1)
        var values = [Float](repeating: 0, count: 2000)
        for k in stride(from: 0, to: 2000, by: 214) { values[k] = 1 } // bars of 2.14 s at 100 fps
        let grid = TempoGrid.suggested(
            from: tempo, accents: OnsetEnvelope(values: values, frameRate: 100), firstEventTime: 0, duration: 20
        )
        #expect(grid.downbeat < 0.01, "downbeat \(grid.downbeat)")
    }

    @Test func gridPrefersOnBeatPhase() {
        // Tempo estimate locked to the off-beats; bass accents sit on the beats (0, 0.5, 1.0, …).
        let tempo = TempoEstimate(bpm: 120, beatOffset: 0.25, confidence: 1)
        var values = [Float](repeating: 0, count: 1000)
        for k in stride(from: 0, to: 1000, by: 50) { values[k] = 1 } // frameRate 100 → every 0.5 s
        for k in stride(from: 0, to: 1000, by: 200) { values[k] = 2 } // stronger every bar (2 s)
        let grid = TempoGrid.suggested(
            from: tempo, accents: OnsetEnvelope(values: values, frameRate: 100), firstEventTime: 0.02, duration: 10
        )
        #expect(abs(grid.downbeat) < 0.001, "downbeat \(grid.downbeat)")
    }
}
