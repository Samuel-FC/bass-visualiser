import Foundation
import Testing
@testable import BassCore

@Suite("Realistic mix")
struct RealisticMixTests {
    static let sampleRate = 22_050.0
    static let audio = MonoAudio(samples: RealisticMix.render(sampleRate: sampleRate), sampleRate: sampleRate)

    @Test func transcribesBassUnderDrumsVocalAndKeys() throws {
        let result = try AnalysisPipeline.analyze(audio: Self.audio)
        let score = NoteScore.score(result.notes, truth: RealisticMix.bassTruth)
        let above = result.notes.filter { $0.midi > 50 }.count
        print("REALISTIC \(score) · notes above D3: \(above) · tempo \(result.tempo.map { String(format: "%.1f", $0.bpm) } ?? "-")")
        #expect(score.f1 >= 0.9, "\(score)")
        #expect(score.precision >= 0.85, "\(score)")
        #expect(above == 0, "vocal/keys leaked into the bass line")
    }

    /// Four-on-the-floor kick under pumping 8ths: kicks land on top of bass notes.
    @Test func pumpingEighthsUnderFourOnTheFloorKick() throws {
        let audio = MonoAudio(samples: RealisticMix.Pumping.render(sampleRate: Self.sampleRate), sampleRate: Self.sampleRate)
        let result = try AnalysisPipeline.analyze(audio: audio)
        let score = NoteScore.score(result.notes, truth: RealisticMix.Pumping.bassTruth)
        print("PUMPING \(score) · tempo \(result.tempo.map { String(format: "%.1f", $0.bpm) } ?? "-")")
        #expect(score.f1 >= 0.85, "\(score)")
        #expect(score.fragmentation <= 1.2, "\(score)")
    }

    @Test func ceilingKeepsHighNotesOut() throws {
        var settings = AnalysisSettings()
        settings.tracker.highestNote = 48
        let result = try AnalysisPipeline.analyze(audio: Self.audio, settings: settings)
        #expect(result.notes.allSatisfy { $0.midi <= 48 })
        #expect(!result.notes.isEmpty)
    }
}
