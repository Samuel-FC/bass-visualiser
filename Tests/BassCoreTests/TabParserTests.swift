import Foundation
import Testing
@testable import BassCore

@Suite("Tab parser & comparison")
struct TabParserTests {
    /// Reference-style layout: one leading dash, two characters per 8th, two-digit frets, h and / marks.
    static let referenceStyle = """
    Some title
    G|-----------------|-----------6-----|
    D|---4-5-6---------|-11h13-----6h8-|
    A|-9-------------9-|-----------------|
    E|-----------9-11--|-------------2/--|
     1 + 2 + 3 + 4 +   1 + 2 + 3 + 4 +
    """

    @Test func parsesReferenceLayout() throws {
        let bars = TabParser.parse(Self.referenceStyle)
        #expect(bars.count == 2)
        #expect(bars[0].slotsPerBar == 8)
        let first = bars[0].events.map { "\($0.slot):\(Pitch.name(midi: $0.midi, ascii: true))" }
        #expect(first == ["0:F#2", "1:F#2", "2:G2", "3:G#2", "5:C#2", "6:D#2", "7:F#2"])
        let second = bars[1].events
        // "11h13": 11 on slot 0, 13 (hammer-on) right-aligned to slot 2.
        #expect(second.contains { $0.slot == 0 && $0.fret == 11 && $0.string == 2 })
        #expect(second.contains { $0.slot == 2 && $0.fret == 13 && $0.technique == "h" })
        #expect(second.contains { $0.slot == 5 && $0.string == 3 && $0.fret == 6 })
    }

    @Test func roundTripsOurOwnASCII() {
        let grid = TempoGrid(bpm: 120, beatsPerBar: 4, beatUnit: 4, downbeat: 0)
        let notes = [
            Note(midi: 28, start: 0, end: 0.2, position: FretPosition(string: 0, fret: 0)),
            Note(midi: 33, start: 0.5, end: 0.7, position: FretPosition(string: 1, fret: 0)),
            Note(midi: 40, start: 1.25, end: 1.4, position: FretPosition(string: 2, fret: 2)),
        ]
        let document = TabDocument.make(title: "t", notes: notes, grid: grid, tuning: .standardBass)
        #expect(document.stepsPerSlot == 2) // all on 8ths → written as an 8th-note tab
        let bars = TabParser.parse(ASCIITabRenderer.render(document))
        #expect(bars.count == 1)
        #expect(bars[0].slotsPerBar == 8)
        #expect(bars[0].events.map(\.slot) == [0, 2, 5])
        #expect(bars[0].events.map(\.midi) == [28, 33, 40])
    }

    @Test func comparisonScoresIdenticalTabsPerfectly() {
        let grid = TempoGrid(bpm: 120, beatsPerBar: 4, beatUnit: 4, downbeat: 0)
        let bars = TabParser.parse(Self.referenceStyle)
        // Rebuild the first reference bar as generated notes (8th = 0.25 s).
        let notes = bars[0].events.map {
            Note(midi: $0.midi, start: Double($0.slot) * 0.25, end: Double($0.slot) * 0.25 + 0.2,
                 position: FretPosition(string: $0.string, fret: $0.fret))
        }
        let document = TabDocument.make(title: "t", notes: notes, grid: grid, tuning: .standardBass)
        let score = TabComparison.compare(document, reference: bars, riff: bars[0].events.map(\.midi))
        #expect(score.exactBars == 1)
        #expect(score.placementAgreement == 1)
        #expect(score.riffOccurrences == 1)
    }

    @Test func phraseFinderToleratesSmallErrors() {
        let riff = [54, 49, 51, 54, 49, 54, 53, 51, 52, 53]
        var sequence = [40, 41] + riff + [30] + riff + [33]
        sequence[5] = 60          // one wrong note in the first occurrence
        sequence.remove(at: 16)   // one missing note in the second
        let found = TabComparison.findPhrase(riff, in: sequence, equal: ==)
        #expect(found.count == 2)
    }
}
