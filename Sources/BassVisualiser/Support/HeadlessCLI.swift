import BassCore
import Foundation

/// Command-line mode (no UI), for scripting and verification:
///
///     BassVisualiser --analyze=/path/song.wav [--pdf=out.pdf] [--ascii] [--notes-csv=notes.csv]
///                    [--cutoff=350] [--sensitivity=0.5] [--letter]
///
/// Runs the full pipeline, prints a summary and exits before any window is created.
enum HeadlessCLI {
    static func value(_ flag: String) -> String? {
        let prefix = flag + "="
        return CommandLine.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    static func flag(_ name: String) -> Bool { CommandLine.arguments.contains(name) }

    static func runIfRequested() {
        guard let path = value("--analyze") else { return }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var settings = AnalysisSettings()
        if let cutoff = value("--cutoff").flatMap(Double.init) { settings.lowPassCutoff = cutoff }
        if let sensitivity = value("--sensitivity").flatMap(Double.init) { settings.tracker.sensitivity = sensitivity }

        do {
            let started = Date()
            let result = try AnalysisPipeline.analyze(url: url, settings: settings)
            let elapsed = Date().timeIntervalSince(started)
            let title = url.deletingPathExtension().lastPathComponent
            let document = TabDocument.make(title: title, notes: result.notes, grid: result.grid, tuning: .standardBass)

            print("file:      \(url.lastPathComponent)")
            print(String(format: "duration:  %.2f s (analysed in %.2f s)", result.duration, elapsed))
            if let tempo = result.tempo {
                print(String(format: "tempo:     %.2f BPM (confidence %.2f), downbeat %.3f s", tempo.bpm, tempo.confidence, result.grid.downbeat))
            }
            print("notes:     \(result.notes.count) in \(document.measures.count) bars")

            if let csv = value("--notes-csv") {
                var lines = ["start,end,midi,name,string,fret,confidence"]
                for note in result.notes {
                    let string = note.position.map { String($0.string) } ?? ""
                    let fret = note.position.map { String($0.fret) } ?? ""
                    lines.append(String(format: "%.4f,%.4f,%d,%@,%@,%@,%.2f", note.start, note.end, note.midi, Pitch.name(midi: note.midi, ascii: true), string, fret, note.confidence))
                }
                try lines.joined(separator: "\n").appending("\n").write(toFile: csv, atomically: true, encoding: .utf8)
                print("csv:       \(csv)")
            }
            if let pdf = value("--pdf") {
                let style: TabPDFRenderer.Style = flag("--letter") ? .letter : .forLocale()
                try TabPDFRenderer.write(document, to: URL(fileURLWithPath: pdf), style: style)
                print("pdf:       \(pdf)")
            }
            if flag("--ascii") {
                print("")
                print(ASCIITabRenderer.render(document))
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
