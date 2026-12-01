import Foundation
import Testing
@testable import BassCore

@Suite("Transposition")
struct TranspositionTests {
    let tuning = Tuning.standardBass

    func line(_ pitches: [Int]) -> [Note] {
        pitches.enumerated().map { i, midi in Note(midi: midi, start: Double(i) * 0.5, end: Double(i) * 0.5 + 0.4) }
    }

    @Test func movesEveryNoteBySemitones() {
        let notes = Transposition.retarget(line([28, 33, 40, 43]), from: 0, to: 3, tuning: tuning)
        #expect(notes.map(\.midi) == [31, 36, 43, 46])
        #expect(notes.allSatisfy { $0.octaveShift == 0 })
    }

    @Test func notesBelowLowEMoveUpAnOctave() {
        // E1 and F1 would be D1 and D#1 a whole step down: not on a 4-string, so they're written an octave up.
        let notes = Transposition.retarget(line([28, 29, 31, 40]), from: 0, to: -2, tuning: tuning)
        #expect(notes.map(\.midi) == [38, 39, 29, 38])
        #expect(notes.map(\.octaveShift) == [1, 1, 0, 0])
        let assigned = FretAssigner(tuning: tuning).assign(notes)
        #expect(assigned.allSatisfy { $0.position != nil })
    }

    @Test func notesAboveTheRangeMoveDownAnOctave() {
        let notes = Transposition.retarget(line([60, 64]), from: 0, to: 5, tuning: tuning)
        #expect(notes.map(\.midi) == [53, 57])
        #expect(notes.map(\.octaveShift) == [-1, -1])
    }

    @Test func goingBackRestoresTheOriginalExactly() {
        let original = line([28, 29, 31, 33, 35, 40, 43, 52, 64])
        var notes = original
        var key = 0
        for target in [-2, -7, 5, 12, -12, 3, 0] {
            notes = Transposition.retarget(notes, from: key, to: target, tuning: tuning)
            key = target
            #expect(notes.allSatisfy { Transposition.playableRange(for: tuning).contains($0.midi) })
        }
        #expect(notes.map(\.midi) == original.map(\.midi))
        #expect(notes.allSatisfy { $0.octaveShift == 0 })
    }

    @Test func lockedFingeringStaysOnItsString() {
        let low = Note(midi: 33, start: 0, end: 0.4, position: FretPosition(string: 0, fret: 5), isPositionLocked: true)
        let folded = Note(midi: 28, start: 0.5, end: 0.9, position: FretPosition(string: 0, fret: 0), isPositionLocked: true)
        let notes = Transposition.retarget([low, folded], from: 0, to: -2, tuning: tuning)
        // A1 on the E string, fret 5 → G1 on the E string, fret 3: still locked.
        #expect(notes[0].midi == 31)
        #expect(notes[0].position == FretPosition(string: 0, fret: 3))
        #expect(notes[0].isPositionLocked)
        // The open E moved up an octave: its old string choice no longer applies.
        #expect(notes[1].midi == 38)
        #expect(!notes[1].isPositionLocked)
        #expect(notes[1].position == nil)

        // A shift past the last fret unlocks the note.
        let high = Note(midi: 62, start: 0, end: 0.4, position: FretPosition(string: 3, fret: 19), isPositionLocked: true)
        let moved = Transposition.retarget([high], from: 0, to: 2, tuning: tuning)[0]
        #expect(moved.midi == 64)
        #expect(!moved.isPositionLocked)
    }

    @Test func sameKeyChangesNothing() {
        let notes = FretAssigner(tuning: tuning).assign(line([28, 33]))
        #expect(Transposition.retarget(notes, from: 2, to: 2, tuning: tuning) == notes)
    }

    @Test func labels() {
        #expect(Transposition.label(0) == "0")
        #expect(Transposition.label(2) == "+2")
        #expect(Transposition.label(-3) == "−3")
        #expect(Transposition.description(0) == nil)
        #expect(Transposition.description(1) == "Transposed +1 semitone")
        #expect(Transposition.description(-5) == "Transposed −5 semitones")
    }

    @Test func chordsTransposeWithTheSong() {
        let slash = ChordLabel(start: 0, end: 1, root: 1, quality: .minor7, bass: 4) // C#m7/E
        #expect(slash.transposed(by: 2).name == "D#m7/F#")
        #expect(ChordLabel(start: 0, end: 1, root: 0).transposed(by: -3).name == "A")
        #expect(ChordLabel(start: 0, end: 1, root: 11).transposed(by: 13).name == "C")
        #expect(ChordLabel(start: 0, end: 1, root: nil).transposed(by: 4).isNoChord)
    }

    @Test func tabSubtitleMentionsTheKey() {
        let grid = TempoGrid(bpm: 120, beatsPerBar: 4, beatUnit: 4, downbeat: 0.5)
        let notes = FretAssigner(tuning: tuning).assign(line([28, 31]))
        let document = TabDocument.make(title: "Song", notes: notes, grid: grid, tuning: tuning, transposition: -2)
        #expect(document.subtitle == "Standard (E A D G) · ♩ = 120 · 4/4 · Transposed −2 semitones")
        #expect(ASCIITabRenderer.render(document).contains("Transposed −2 semitones"))
    }

    @Test func transcriptsFromOlderVersionsStillLoad() throws {
        // Saved by 0.2.x: no transposition, notes without octaveShift.
        let json = """
        {"grid":{"beatUnit":4,"beatsPerBar":4,"bpm":100,"downbeat":0.5},
         "notes":[{"confidence":1,"end":0.9,"id":"7E1F3C2A-34B5-4C8D-9E0F-112233445566","isPositionLocked":false,
                   "midi":28,"position":{"fret":0,"string":0},"start":0.5,"velocity":1}],
         "savedAt":"2026-11-20T10:00:00Z","version":1}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(SavedTranscript.self, from: Data(json.utf8))
        #expect(saved.transposition == 0)
        #expect(saved.notes.first?.octaveShift == 0)
        #expect(saved.notes.first?.midi == 28)
    }

    @Test func transpositionIsSavedWithTheNotes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-transpose-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TranscriptStore(directory: dir)
        let audio = dir.appendingPathComponent("song.wav")
        let notes = Transposition.retarget(line([28, 33]), from: 0, to: -2, tuning: tuning)
        try store.save(SavedTranscript(notes: notes, grid: TempoGrid(), settings: AnalysisSettings(), transposition: -2), for: audio)
        let loaded = try #require(store.load(for: audio))
        #expect(loaded.transposition == -2)
        #expect(loaded.notes.map(\.midi) == [38, 31])
        #expect(loaded.notes.map(\.octaveShift) == [1, 0])
    }
}
