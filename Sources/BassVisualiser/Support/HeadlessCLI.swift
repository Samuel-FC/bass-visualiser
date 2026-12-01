import BassCore
import Foundation

/// Command-line mode (no UI), for scripting and verification:
///
///     BassVisualiser --analyze=/path/song.wav [--pdf=out.pdf] [--ascii] [--notes-csv=notes.csv]
///                    [--cutoff=350] [--sensitivity=0.5] [--letter] [--transpose=-2]
///     BassVisualiser --analyze=https://youtu.be/… [--download-dir=/path] …
///
/// Runs the full pipeline, prints a summary and exits before any window is created. A web link is
/// downloaded with yt-dlp first, into `--download-dir` or the download folder from Settings.
enum HeadlessCLI {
    static func value(_ flag: String) -> String? {
        let prefix = flag + "="
        return CommandLine.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    static func flag(_ name: String) -> Bool { CommandLine.arguments.contains(name) }

    /// Plausibility diagnostics for files without ground truth: register, note lengths, fragmentation.
    static func printStats(_ notes: [Note]) {
        guard !notes.isEmpty else { return }
        let durations = notes.map(\.duration).sorted()
        let short = notes.filter { $0.duration < 0.1 }.count
        let high = notes.filter { $0.midi > 48 }.count
        let percent = { (n: Int) in String(format: "%.0f%%", 100 * Double(n) / Double(notes.count)) }
        print(String(format: "median length: %.0f ms · under 100 ms: %@ · above C3: %@",
                     durations[durations.count / 2] * 1000, percent(short), percent(high)))
        var histogram: [Int: Int] = [:]
        for note in notes { histogram[note.midi, default: 0] += 1 }
        let peak = histogram.values.max() ?? 1
        for midi in histogram.keys.sorted(by: >) {
            let count = histogram[midi] ?? 0
            let bar = String(repeating: "█", count: max(1, count * 40 / peak))
            print("  \(Pitch.name(midi: midi, ascii: true).padding(toLength: 4, withPad: " ", startingAt: 0)) \(String(count).padding(toLength: 4, withPad: " ", startingAt: 0)) \(bar)")
        }
    }

    static func runIfRequested() {
        guard let path = value("--analyze") else { return }
        var settings = AnalysisSettings()
        if let cutoff = value("--cutoff").flatMap(Double.init) { settings.lowPassCutoff = cutoff }
        if let sensitivity = value("--sensitivity").flatMap(Double.init) { settings.tracker.sensitivity = sensitivity }

        if flag("--no-separate") { settings.separateBass = false }
        if flag("--no-chords") { settings.detectChords = false }
        if let style = value("--fingering") {
            switch style {
            case "lowest": settings.fingering = .lowestFrets
            case "position": settings.fingering = .position
            default: settings.fingering = .thickStrings
            }
        }
        let separation = SeparationService()

        do {
            let url = try resolveInput(path)
            if flag("--separate"), !separation.isModelInstalled {
                print("installing separation model (\(separation.modelInfo.byteCount / 1_000_000) MB)…")
                let semaphore = DispatchSemaphore(value: 0)
                let box = ErrorBox()
                Task.detached {
                    do {
                        try await separation.installModel { fraction in
                            FileHandle.standardError.write(Data(String(format: "\rdownload %3.0f%%", fraction * 100).utf8))
                        }
                    } catch {
                        box.error = error
                    }
                    semaphore.signal()
                }
                semaphore.wait()
                FileHandle.standardError.write(Data("\n".utf8))
                if let error = box.error { throw error }
            }
            let started = Date()
            let result = try AnalysisPipeline.analyze(url: url, settings: settings, separation: separation) { progress in
                if flag("--verbose") {
                    FileHandle.standardError.write(Data(String(format: "\r%3.0f%% %@          ", progress.fraction * 100, progress.stage).utf8))
                }
            }
            let elapsed = Date().timeIntervalSince(started)
            let title = url.deletingPathExtension().lastPathComponent
            // `--transpose=<semitones>` writes the CSV, PDF and ASCII tab in another key.
            let transposition = value("--transpose").flatMap(Int.init).map {
                min(max($0, Transposition.range.lowerBound), Transposition.range.upperBound)
            } ?? 0
            let notes = transposition == 0 ? result.notes : FretAssigner(tuning: .standardBass, style: settings.fingering)
                .assign(Transposition.retarget(result.notes, from: 0, to: transposition, tuning: .standardBass))
            let document = TabDocument.make(
                title: title, notes: notes, grid: result.grid, tuning: .standardBass,
                chords: result.chords.map { $0.transposed(by: transposition) }, transposition: transposition
            )

            print("file:      \(url.lastPathComponent)")
            print(String(format: "duration:  %.2f s (analysed in %.2f s)", result.duration, elapsed))
            print("source:    \(result.stems == nil ? "full mix" : "separated bass stem (HTDemucs)")")
            if let tempo = result.tempo {
                print(String(format: "tempo:     %.2f BPM (confidence %.2f), downbeat %.3f s", tempo.bpm, tempo.confidence, result.grid.downbeat))
            }
            print("notes:     \(result.notes.count) in \(document.measures.count) bars")
            if let transposed = Transposition.description(transposition) {
                let moved = notes.filter { $0.octaveShift != 0 }.count
                print("key:       \(transposed) (\(moved) note\(moved == 1 ? "" : "s") moved an octave to stay on the bass)")
            }

            if flag("--stats") {
                if let tuning = result.tuning {
                    print(String(format: "tuning:    %+.1f cents (A = %.1f Hz, consistency %.2f)", tuning.cents, tuning.referenceA, tuning.consistency))
                }
                print("chords:    \(ChordLabel.forDisplay(result.chords, minimumDuration: result.grid.secondsPerBeat).count) changes")
                printStats(result.notes)
            }

            if let csv = value("--notes-csv") {
                var lines = ["start,end,midi,name,string,fret,confidence,velocity"]
                for note in notes {
                    let string = note.position.map { String($0.string) } ?? ""
                    let fret = note.position.map { String($0.fret) } ?? ""
                    lines.append(String(format: "%.4f,%.4f,%d,%@,%@,%@,%.2f,%.2f", note.start, note.end, note.midi, Pitch.name(midi: note.midi, ascii: true), string, fret, note.confidence, note.velocity))
                }
                try lines.joined(separator: "\n").appending("\n").write(toFile: csv, atomically: true, encoding: .utf8)
                print("csv:       \(csv)")
            }
            if let pdf = value("--pdf") {
                let style: TabPDFRenderer.Style = flag("--letter") ? .letter : .forLocale()
                try TabPDFRenderer.write(document, to: URL(fileURLWithPath: pdf), style: style)
                print("pdf:       \(pdf)")
            }
            if let referencePath = value("--compare-tab") {
                let text = try String(contentsOfFile: (referencePath as NSString).expandingTildeInPath, encoding: .utf8)
                let reference = TabParser.parse(text)
                let comparison = TabComparison.compareAllPhases(
                    notes: result.notes, grid: result.grid, tuning: .standardBass,
                    reference: reference, riff: TabParser.phrase(in: text)
                )
                print("")
                print("compared with \(URL(fileURLWithPath: referencePath).lastPathComponent) (\(reference.count) reference bars):")
                print(comparison.asIs.description.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))
                if comparison.shiftInEighths != 0 {
                    print("  with bar 1 moved \(comparison.shiftInEighths) eighth(s) later (best alignment):")
                    print(comparison.best.description.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n"))
                }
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

extension HeadlessCLI {
    /// A local path, or an http(s) link that is downloaded first.
    static func resolveInput(_ argument: String) throws -> URL {
        guard MediaDownloader.isWebURL(argument), let link = MediaDownloader.normalizedURL(argument) else {
            return URL(fileURLWithPath: (argument as NSString).expandingTildeInPath)
        }
        let defaults = UserDefaults.standard
        let folder = value("--download-dir").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? DownloadPreferences.folder(in: defaults)
        var locator = ToolLocator()
        if let override = DownloadPreferences.ytDlpOverride(in: defaults) { locator.overrides[.ytDlp] = override }
        guard let downloader = MediaDownloader(locator: locator) else { throw MediaDownloadError.toolMissing }
        print("download:  \(link.absoluteString) → \(folder.path)")
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Task.detached {
            do {
                box.file = try await downloader.download(link, to: folder) { progress in
                    let line = "\r" + progress.summary.padding(toLength: 40, withPad: " ", startingAt: 0)
                    FileHandle.standardError.write(Data(line.utf8))
                }
            } catch {
                box.error = error
            }
            semaphore.signal()
        }
        semaphore.wait()
        FileHandle.standardError.write(Data("\n".utf8))
        if let error = box.error { throw error }
        guard let file = box.file else { throw MediaDownloadError.noOutputFile }
        return file
    }
}

private final class ErrorBox: @unchecked Sendable {
    var error: Error?
}

private final class ResultBox: @unchecked Sendable {
    var file: URL?
    var error: Error?
}
