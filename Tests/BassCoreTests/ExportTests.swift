import Foundation
import PDFKit
import Testing
@testable import BassCore

@Suite("Quantizer & tab layout")
struct TabLayoutTests {
    let grid = TempoGrid(bpm: 120, beatsPerBar: 4, beatUnit: 4, downbeat: 0.5) // 16th = 0.125 s

    func note(_ midi: Int, _ start: Double, _ end: Double, string: Int, fret: Int, confidence: Float = 1) -> Note {
        Note(midi: midi, start: start, end: end, confidence: confidence, position: FretPosition(string: string, fret: fret))
    }

    @Test func quantizesToSixteenths() {
        let items = Quantizer.quantize([
            note(28, 0.51, 0.74, string: 0, fret: 0),   // step 0, 2 long
            note(33, 0.74, 1.30, string: 1, fret: 0),   // step 2 (0.75), until 1.25 → 6
            note(31, 1.20, 1.40, string: 0, fret: 3),   // step 6 (1.25), ends at 7 → trims previous to 4
        ], grid: grid)
        #expect(items.map(\.step) == [0, 2, 6])
        #expect(items.map(\.length) == [2, 4, 1])
    }

    @Test func collisionKeepsStrongerNote() {
        let items = Quantizer.quantize([
            note(28, 0.50, 0.60, string: 0, fret: 0, confidence: 0.3),
            note(40, 0.53, 0.70, string: 2, fret: 2, confidence: 0.9),
        ], grid: grid)
        #expect(items.count == 1)
        #expect(items[0].note.midi == 40)
    }

    @Test func barsAndPickups() {
        let notes = [
            note(26 + 2, 0.25, 0.4, string: 0, fret: 0), // before the downbeat → pickup bar 0
            note(33, 0.5, 0.7, string: 1, fret: 0),       // bar 1, step 0
            note(38, 2.75, 3.0, string: 2, fret: 0),      // bar 2, step 2 (2.5 = bar 2 start)
            note(40, 5.0, 5.2, string: 2, fret: 2),       // bar 3? 4.5 = bar 3 start → step 4
        ]
        let doc = TabDocument.make(title: "Test", notes: notes, grid: grid, tuning: .standardBass)
        #expect(doc.measures.map(\.number) == [0, 1, 2, 3])
        #expect(doc.measures[0].events.map(\.step) == [14])
        #expect(doc.measures[2].events.map(\.step) == [2])
        #expect(doc.measures[3].events.map(\.step) == [4])
        #expect(doc.subtitle == "Standard (E A D G) · ♩ = 120 · 4/4")
    }

    @Test func finestStride() {
        let m = TabMeasure(index: 0, events: [
            TabEvent(noteID: UUID(), step: 0, length: 2, string: 0, fret: 0, midi: 28),
            TabEvent(noteID: UUID(), step: 6, length: 2, string: 0, fret: 0, midi: 28),
        ])
        #expect(TabDocument.finestStride(of: m, stepsPerBar: 16) == 2)
    }

    @Test func asciiSnapshot() {
        let notes = [
            note(28, 0.5, 0.75, string: 0, fret: 0),
            note(31, 1.0, 1.25, string: 0, fret: 3),
            note(33, 1.5, 1.75, string: 1, fret: 0),
            note(38, 2.5, 2.75, string: 2, fret: 0),
            note(40, 3.0, 3.25, string: 2, fret: 2),
        ]
        let doc = TabDocument.make(title: "Riff", notes: notes, grid: grid, tuning: .standardBass)
        let text = ASCIITabRenderer.render(doc)
        let expected = """
        Riff
        Standard (E A D G) · ♩ = 120 · 4/4

          1                 2
        G|-----------------|-----------------|
        D|-----------------|-0---2-----------|
        A|---------0-------|-----------------|
        E|-0---3-----------|-----------------|
           1 + 2 + 3 + 4 +   1 + 2 + 3 + 4 +

        """
        #expect(text == expected, "\n\(text)")
    }

    @Test func sixteenthNotesKeepTheSixteenthGrid() {
        let notes = [note(28, 0.5, 0.6, string: 0, fret: 0), note(31, 0.625, 0.75, string: 0, fret: 3)] // 16th apart
        let doc = TabDocument.make(title: "S", notes: notes, grid: grid, tuning: .standardBass)
        #expect(doc.stepsPerSlot == 1)
        let text = ASCIITabRenderer.render(doc, includeHeader: false)
        #expect(text.contains("E|-0-3"))
        #expect(text.contains("1 e + a 2 e + a"))
    }

    @Test func asciiWidensCellsForTwoDigitFrets() {
        let doc = TabDocument.make(title: "Hi", notes: [note(40, 0.5, 0.6, string: 0, fret: 12)], grid: grid, tuning: .standardBass)
        let line = ASCIITabRenderer.render(doc, includeHeader: false).split(separator: "\n").first { $0.hasPrefix("E|") }!
        // 8th-note grid with 3-character cells: leading dash + 8 × 3.
        #expect(line == "E|-12" + String(repeating: "-", count: 22) + "|")
    }
}

@Suite("PDF export")
struct PDFExportTests {
    @Test func rendersReadablePDF() throws {
        let grid = TempoGrid(bpm: 112, beatsPerBar: 4, beatUnit: 4, downbeat: 0)
        var notes: [Note] = []
        // 40 bars of 8th notes → several systems and more than one page.
        for i in 0..<(40 * 8) {
            let midi = [28, 31, 33, 35, 36, 38, 40, 43][i % 8]
            let start = Double(i) * 0.25 * 60 / 112 * 2
            notes.append(Note(midi: midi, start: start, end: start + 0.2))
        }
        notes = FretAssigner().assign(notes)
        let doc = TabDocument.make(title: "Synthetic Groove", notes: notes, grid: grid, tuning: .standardBass)
        let data = TabPDFRenderer.render(doc, style: .a4)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount >= 2)
        let page = try #require(pdf.page(at: 0))
        #expect(abs(page.bounds(for: .mediaBox).width - 595.28) < 0.5)
        let text = page.string ?? ""
        #expect(text.contains("Synthetic Groove"))
        #expect(text.contains("112"))
        #expect(text.contains("Page 1 of \(pdf.pageCount)"))
        #expect((pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) == "Synthetic Groove")
    }

    @Test func emptyDocumentStillRenders() throws {
        let doc = TabDocument.make(title: "Empty", notes: [], grid: TempoGrid(), tuning: .standardBass)
        let pdf = try #require(PDFDocument(data: TabPDFRenderer.render(doc)))
        #expect(pdf.pageCount == 1)
    }
}

@Suite("Transcript store")
struct TranscriptStoreTests {
    @Test func roundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = dir.appendingPathComponent("song.wav")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: audio)

        let store = TranscriptStore(directory: dir.appendingPathComponent("store"))
        #expect(store.load(for: audio) == nil)
        let note = Note(midi: 33, start: 1, end: 2, position: FretPosition(string: 1, fret: 0), isPositionLocked: true)
        try store.save(SavedTranscript(notes: [note], grid: TempoGrid(bpm: 97), settings: AnalysisSettings()), for: audio)
        let loaded = try #require(store.load(for: audio))
        #expect(loaded.notes == [note])
        #expect(loaded.grid.bpm == 97)

        // Changing the file invalidates the key.
        try Data([1, 2, 3, 4]).write(to: audio)
        #expect(store.load(for: audio) == nil)
    }
}
