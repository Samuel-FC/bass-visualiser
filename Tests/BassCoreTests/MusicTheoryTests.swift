import Testing
@testable import BassCore

@Suite("Pitch & tuning")
struct MusicTheoryTests {
    @Test func bassRangeFrequencies() {
        #expect(abs(Pitch.frequency(midi: 28) - 41.2034) < 0.001)
        #expect(abs(Pitch.frequency(midi: 64) - 329.628) < 0.001)
        #expect(abs(Pitch.midi(frequency: 110) - 45) < 1e-9)
    }

    @Test func noteNames() {
        #expect(Pitch.name(midi: 28) == "E1")
        #expect(Pitch.name(midi: 33) == "A1")
        #expect(Pitch.name(midi: 60) == "C4")
        #expect(Pitch.name(midi: 30, ascii: true) == "F#1")
    }

    @Test func standardBassPositions() {
        let tuning = Tuning.standardBass
        #expect(tuning.stringNames == ["E", "A", "D", "G"])
        // A2 (MIDI 45) is playable on all four strings.
        #expect(tuning.positions(for: 45) == [
            FretPosition(string: 0, fret: 17),
            FretPosition(string: 1, fret: 12),
            FretPosition(string: 2, fret: 7),
            FretPosition(string: 3, fret: 2),
        ])
        // E1 only on the open E string; below the tuning range nothing.
        #expect(tuning.positions(for: 28) == [FretPosition(string: 0, fret: 0)])
        #expect(tuning.positions(for: 27).isEmpty)
        #expect(tuning.midi(at: FretPosition(string: 3, fret: 5)) == 48)
    }
}

@Suite("Tempo grid")
struct TempoGridTests {
    @Test func conversions() {
        let grid = TempoGrid(bpm: 120, beatsPerBar: 4, beatUnit: 4, downbeat: 0.5)
        #expect(grid.secondsPerBeat == 0.5)
        #expect(grid.secondsPerSixteenth == 0.125)
        #expect(grid.sixteenthsPerBar == 16)
        #expect(grid.nearestSixteenth(to: 0.5 + 0.13) == 1)
        #expect(grid.barIndex(at: 0.4) == -1)
        #expect(grid.barIndex(at: 2.6) == 1)
        #expect(grid.positionLabel(at: 0.5) == "1.1")
        #expect(grid.positionLabel(at: 3.0) == "2.2")
    }

    @Test func compoundMeter() {
        let grid = TempoGrid(bpm: 180, beatsPerBar: 6, beatUnit: 8)
        #expect(grid.sixteenthsPerBeat == 2)
        #expect(grid.sixteenthsPerBar == 12)
    }

    @Test func gridLines() {
        let grid = TempoGrid(bpm: 60, beatsPerBar: 4, beatUnit: 4, downbeat: 0)
        let lines = grid.lines(in: 0...4)
        #expect(lines.count == 5)
        #expect(lines.first?.kind == .bar)
        #expect(lines.last?.kind == .bar)
        #expect(lines[1].kind == .beat)
        #expect(lines.last?.bar == 1)
    }
}
