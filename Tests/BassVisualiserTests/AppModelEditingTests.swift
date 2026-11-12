import Foundation
import Testing
@testable import BassCore
@testable import BassVisualiser

@MainActor
@Suite("App model editing", .serialized)
struct AppModelEditingTests {
    /// Writes a short synthetic bass line to a temp WAV.
    static func makeAudio(in directory: URL) throws -> URL {
        let rate = 44_100.0
        let pitches = [28, 31, 33, 35, 36, 38, 40, 43]
        var samples = [Float](repeating: 0, count: Int(5 * rate))
        for (i, midi) in pitches.enumerated() {
            let f0 = Pitch.frequency(midi: midi)
            let start = Int((0.5 + Double(i) * 0.5) * rate)
            for n in 0..<Int(0.45 * rate) where start + n < samples.count {
                let t = Double(n) / rate
                let env = min(1, t / 0.004) * exp(-t * 2.5)
                samples[start + n] += Float(0.3 * env * (0.8 * sin(2 * .pi * f0 * t) + 0.6 * sin(4 * .pi * f0 * t)))
            }
        }
        let url = directory.appendingPathComponent("line.wav")
        try AudioLoader.writeWAV(MonoAudio(samples: samples, sampleRate: rate), to: url)
        return url
    }

    static func openAndAnalyse(_ model: AppModel, _ url: URL) async throws {
        model.open(url: url)
        for _ in 0..<600 where model.isAnalyzing || model.analysis == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.analysisState == .done)
    }

    func withModel(_ body: (AppModel, URL, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TranscriptStore(directory: dir.appendingPathComponent("store"))
        let audio = try Self.makeAudio(in: dir)
        try await body(AppModel(transcriptStore: store), audio, dir)
    }

    @Test func analysisFindsTheLine() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            #expect(model.notes.map(\.midi) == [28, 31, 33, 35, 36, 38, 40, 43])
            #expect(model.notes.allSatisfy { $0.position != nil })
            #expect(model.heatmapImage != nil)
            #expect(!model.canUndo)
        }
    }

    @Test func transposeUndoRedo() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            let first = try #require(model.notes.first)
            model.select(first.id)
            model.transposeSelected(by: 2) // E1 → F#1
            #expect(model.selectedNote?.midi == 30)
            #expect(model.selectedNote?.position == FretPosition(string: 0, fret: 2))
            #expect(model.canUndo && model.undoTitle.contains("Change Pitch"))
            model.undo()
            #expect(model.selectedNote?.midi == 28)
            model.redo()
            #expect(model.selectedNote?.midi == 30)
            #expect(model.isTranscriptEdited)
        }
    }

    @Test func stringChangesLockThePosition() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            let a1 = try #require(model.notes.first { $0.midi == 33 }) // open A by default
            #expect(a1.position == FretPosition(string: 1, fret: 0))
            model.select(a1.id)
            model.moveSelectedString(by: -1) // → E string, fret 5
            #expect(model.selectedNote?.position == FretPosition(string: 0, fret: 5))
            #expect(model.selectedNote?.isPositionLocked == true)
            // Re-fingering after another edit keeps the locked position.
            model.select(model.notes.last?.id)
            model.transposeSelected(by: -1)
            #expect(model.notes.first { $0.id == a1.id }?.position == FretPosition(string: 0, fret: 5))
        }
    }

    @Test func deleteAndInteractiveMoveAreSingleUndoSteps() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            let count = model.notes.count
            let target = model.notes[3]
            model.select(target.id)
            model.deleteSelectedNote()
            #expect(model.notes.count == count - 1)
            model.undo()
            #expect(model.notes.count == count)

            // A drag = many updates, one undo step.
            model.beginInteractiveEdit()
            for step in 1...10 {
                model.updateNote(target.id) { $0.start = target.start + Double(step) * 0.01; $0.end = target.end + Double(step) * 0.01 }
            }
            model.endInteractiveEdit("Move Note")
            #expect(abs((model.notes.first { $0.id == target.id }?.start ?? 0) - (target.start + 0.1)) < 1e-9)
            model.undo()
            #expect(model.notes.first { $0.id == target.id }?.start == target.start)
        }
    }

    @Test func drawnNoteGetsAFret() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            model.beginInteractiveEdit()
            let id = model.insertDrawnNote(midi: 45, start: 4.5, end: 4.2) // drawn right-to-left
            model.endInteractiveEdit("Draw Note")
            let note = try #require(model.notes.first { $0.id == id })
            #expect(note.start < note.end)
            let position = try #require(note.position)
            #expect(model.tuning.midi(at: position) == 45)
            // Default style prefers the E/A strings; with "Lowest frets" it goes to the G string.
            model.fingeringStyle = .lowestFrets
            #expect(model.notes.first { $0.id == id }?.position == FretPosition(string: 3, fret: 2))
        }
    }

    @Test func editsAreAutosavedAndRestored() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            model.select(model.notes.first?.id)
            model.transposeSelected(by: 1)
            model.grid.bpm = 97
            model.saveTranscriptNow()

            let reopened = AppModel(transcriptStore: model.transcriptStore)
            try await Self.openAndAnalyse(reopened, audio)
            #expect(reopened.notes.first?.midi == 29)
            #expect(reopened.grid.bpm == 97)
            #expect(reopened.restoredSavedEdits != nil)

            reopened.revertToDetected()
            #expect(reopened.notes.first?.midi == 28)
            #expect(reopened.transcriptStore.load(for: audio) == nil)
        }
    }

    @Test func tabDocumentAndText() async throws {
        try await withModel { model, audio, _ in
            try await Self.openAndAnalyse(model, audio)
            let document = model.makeTabDocument()
            #expect(document.measures.flatMap(\.events).count == 8)
            let text = ASCIITabRenderer.render(document)
            #expect(text.contains("E|"))
            #expect(text.hasPrefix("line\n"))
        }
    }
}
