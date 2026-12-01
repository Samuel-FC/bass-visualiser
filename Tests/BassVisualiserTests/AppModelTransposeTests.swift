import Foundation
import Testing
@testable import BassCore
@testable import BassVisualiser

/// Transposing the whole song: notes, chords, audio pitch, undo, autosave.
@MainActor
@Suite("App model transposition", .serialized)
struct AppModelTransposeTests {
    /// The synthetic line from `AppModelEditingTests`: E1 G1 A1 B1 C2 D2 E2 G2.
    static let detected = [28, 31, 33, 35, 36, 38, 40, 43]

    func withModel(_ body: (AppModel, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-transpose-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TranscriptStore(directory: dir.appendingPathComponent("store"))
        let audio = try AppModelEditingTests.makeAudio(in: dir)
        let model = AppModel(transcriptStore: store)
        try await AppModelEditingTests.openAndAnalyse(model, audio)
        #expect(model.notes.map(\.midi) == Self.detected)
        try await body(model, audio)
    }

    @Test func transposingMovesNotesAudioAndChords() async throws {
        try await withModel { model, _ in
            let chordRoots = model.chords.map(\.root)
            model.transposeSong(by: -1)
            model.transposeSong(by: -1)
            #expect(model.transposition == -2)
            // E1 would be D1: written an octave up so it stays on the 4-string.
            #expect(model.notes.map(\.midi) == [38, 29, 31, 33, 34, 36, 38, 41])
            #expect(model.notes.first?.octaveShift == 1)
            #expect(model.notes.allSatisfy { $0.position != nil })
            #expect(model.playback.pitchCents == -200)
            #expect(model.chords.map(\.root) == chordRoots.map { $0.map { ($0 + 10) % 12 } })
            #expect(model.makeTabDocument().subtitle.contains("Transposed −2 semitones"))
            #expect(model.canUndo && model.undoTitle.contains("Transpose"))
            #expect(model.isTranscriptEdited)

            model.transposeSong(by: 2)
            #expect(model.transposition == 0)
            #expect(model.notes.map(\.midi) == Self.detected)
            #expect(model.notes.allSatisfy { $0.octaveShift == 0 })
            #expect(model.playback.pitchCents == 0)
        }
    }

    /// Each `undo()` follows a single action (in the app every click is its own event; within one test
    /// run-loop turn `UndoManager` would group consecutive actions into one step).
    @Test func undoRestoresKeyAndNotesTogether() async throws {
        try await withModel { model, _ in
            let first = try #require(model.notes.first)
            model.setTransposition(3)
            model.undo()
            #expect(model.transposition == 0)
            #expect(model.playback.pitchCents == 0)
            #expect(model.notes.map(\.midi) == Self.detected)
            model.redo()
            #expect(model.transposition == 3)
            #expect(model.playback.pitchCents == 300)
            #expect(model.notes.first?.midi == 31)

            model.select(first.id)
            model.transposeSelected(by: 1) // G1 → G#1, in the new key
            #expect(model.selectedNote?.midi == 32)
            model.undo() // only the note edit
            #expect(model.selectedNote?.midi == 31)
            #expect(model.transposition == 3)
            model.undo() // then the transposition
            #expect(model.transposition == 0)
            #expect(model.notes.map(\.midi) == Self.detected)
            #expect(!model.canUndo)
        }
    }

    @Test func transpositionIsClamped() async throws {
        try await withModel { model, _ in
            model.setTransposition(40)
            #expect(model.transposition == Transposition.range.upperBound)
            #expect(!model.canTransposeUp)
            model.transposeSong(by: 1)
            #expect(model.transposition == Transposition.range.upperBound)
            #expect(model.notes.allSatisfy { Pitch.bassRange.contains($0.midi) })
        }
    }

    @Test func theKeyIsRememberedPerSong() async throws {
        try await withModel { model, audio in
            model.setTransposition(-2)
            model.saveTranscriptNow()

            let reopened = AppModel(transcriptStore: model.transcriptStore)
            reopened.open(url: audio)
            // Known before the analysis finishes, so playback starts in the right key.
            #expect(reopened.transposition == -2)
            #expect(reopened.playback.pitchCents == -200)
            try await AppModelEditingTests.openAndAnalyse(reopened, audio)
            #expect(reopened.transposition == -2)
            #expect(reopened.notes.map(\.midi) == model.notes.map(\.midi))

            // Reverting the notes keeps the key (and keeps remembering it).
            reopened.select(reopened.notes.last?.id)
            reopened.transposeSelected(by: 1)
            reopened.revertToDetected()
            #expect(reopened.transposition == -2)
            #expect(reopened.notes.map(\.midi) == model.notes.map(\.midi))
            reopened.saveTranscriptNow()
            #expect(reopened.transcriptStore.load(for: audio)?.transposition == -2)

            // Back in the original key, reverting forgets the saved transcript as before.
            reopened.setTransposition(0)
            reopened.revertToDetected()
            #expect(reopened.notes.map(\.midi) == Self.detected)
            #expect(reopened.transcriptStore.load(for: audio) == nil)
        }
    }

    @Test func reanalysingKeepsTheKey() async throws {
        try await withModel { model, audio in
            model.setTransposition(5)
            model.analyze()
            for _ in 0..<600 where model.isAnalyzing {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(model.transposition == 5)
            #expect(model.notes.map(\.midi) == Self.detected.map { $0 + 5 })
            #expect(model.transcriptStore.load(for: audio)?.transposition == 5)
        }
    }

    @Test func otherSongsOpenInTheirOwnKey() async throws {
        try await withModel { model, audio in
            model.setTransposition(4)
            let other = audio.deletingLastPathComponent().appendingPathComponent("other.wav")
            try FileManager.default.copyItem(at: audio, to: other)
            try await AppModelEditingTests.openAndAnalyse(model, other)
            #expect(model.transposition == 0)
            #expect(model.playback.pitchCents == 0)
            #expect(model.notes.map(\.midi) == Self.detected)
        }
    }

    @Test func chromaHeatmapFollowsTheKey() async throws {
        try await withModel { model, _ in
            let salience = try #require(model.analysis?.salience)
            let plain = AppModel.bassChroma(of: salience)
            let up = AppModel.bassChroma(of: salience, transposedBy: 2)
            let frame = salience.frameCount / 4
            for pc in 0..<12 {
                #expect(up.values[frame * 12 + (pc + 2) % 12] == plain.values[frame * 12 + pc])
            }
        }
    }
}
