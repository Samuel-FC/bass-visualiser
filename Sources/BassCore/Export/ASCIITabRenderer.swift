import Foundation

/// Plain-text bass tab ("Copy Tab as Text"), in the layout of most published tabs:
///
///        F#                C#/F
///     G|-----------------|-----------------|
///     D|-----------------|-----------------|
///     A|-9-------------9-|-----------9---8-|
///     E|-----------9-11--|-------9---------|
///        1 + 2 + 3 + 4 +   1 + 2 + 3 + 4 +
///
/// One leading dash per bar, two characters per grid slot (three if the line has a two-digit fret),
/// 8th-note slots when the tab needs no 16ths (`TabDocument.stepsPerSlot`).
public enum ASCIITabRenderer {
    public static func render(_ document: TabDocument, barsPerLine: Int? = nil, includeHeader: Bool = true) -> String {
        var output: [String] = []
        if includeHeader {
            output.append(document.title)
            output.append(document.subtitle)
            output.append("")
        }
        guard !document.measures.isEmpty else {
            output.append("(no notes)")
            return output.joined(separator: "\n") + "\n"
        }

        let tuning = document.tuning
        let names = tuning.stringNames
        let nameWidth = names.map(\.count).max() ?? 1
        let slots = document.slotsPerBar
        let perLine = barsPerLine ?? (document.stepsPerSlot == 2 ? 5 : 4)
        let counting = countingSyllables(document)

        var start = 0
        while start < document.measures.count {
            let bars = Array(document.measures[start..<min(start + perLine, document.measures.count)])
            start += perLine
            let cell = bars.contains { $0.events.contains { $0.fret >= 10 } } ? 3 : 2
            let barWidth = 1 + slots * cell
            let prefix = String(repeating: " ", count: nameWidth + 1)

            // Bar numbers and chord changes above the staff.
            var header = [Character](repeating: " ", count: prefix.count + bars.count * (barWidth + 1) + 8)
            var nextFree = 0 // first column not yet used by a label (labels never overprint)
            for (b, bar) in bars.enumerated() {
                let barOrigin = prefix.count + b * (barWidth + 1)
                if bar.number > 0 {
                    let label = String(bar.number)
                    let column = max(barOrigin, nextFree)
                    put(label, at: column, into: &header)
                    nextFree = column + label.count + 1
                }
                for chord in document.chords(in: bar, includeCurrent: b == 0) {
                    let wanted = barOrigin + 1 + (chord.step / document.stepsPerSlot) * cell
                    let column = max(wanted, nextFree)
                    guard column < barOrigin + barWidth + (b == bars.count - 1 ? 8 : 0) else { continue }
                    put(chord.name, at: column, into: &header)
                    nextFree = column + chord.name.count + 1
                }
            }
            output.append(String(header).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))

            for string in stride(from: tuning.stringCount - 1, through: 0, by: -1) {
                var line = names[string].padding(toLength: nameWidth, withPad: " ", startingAt: 0) + "|"
                for bar in bars {
                    var cells = [Character](repeating: "-", count: barWidth)
                    for event in bar.events where event.string == string {
                        let offset = 1 + (event.step / document.stepsPerSlot) * cell
                        for (i, character) in String(event.fret).enumerated() where offset + i < cells.count {
                            cells[offset + i] = character
                        }
                    }
                    line += String(cells) + "|"
                }
                output.append(line)
            }

            // Counting row: "1 + 2 + 3 + 4 +" (8ths) or "1 e + a 2 e + a …" (16ths).
            var count = prefix
            for _ in bars {
                var cells = [Character](repeating: " ", count: barWidth + 1)
                for (slot, syllable) in counting.enumerated() {
                    put(syllable, at: 1 + slot * cell, into: &cells)
                }
                count += String(cells)
            }
            output.append(count.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
            output.append("")
        }
        return output.joined(separator: "\n")
    }

    /// Syllable per grid slot for the counting row.
    static func countingSyllables(_ document: TabDocument) -> [String] {
        let beats = document.grid.beatsPerBar
        let slotsPerBeat = max(1, document.slotsPerBar / max(1, beats))
        let subdivisions: [String] = switch slotsPerBeat {
        case 1: [""]
        case 2: ["", "+"]
        case 4: ["", "e", "+", "a"]
        default: Array(repeating: "", count: slotsPerBeat)
        }
        var syllables: [String] = []
        for beat in 1...max(1, beats) {
            for (i, sub) in subdivisions.enumerated() {
                syllables.append(i == 0 ? String(beat) : sub)
            }
        }
        return Array(syllables.prefix(document.slotsPerBar))
    }

    private static func put(_ text: String, at column: Int, into line: inout [Character]) {
        for (i, character) in text.enumerated() {
            let index = column + i
            if index >= line.count { line.append(contentsOf: Array(repeating: " ", count: index - line.count + 1)) }
            line[index] = character
        }
    }
}
