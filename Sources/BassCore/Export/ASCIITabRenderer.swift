import Foundation

/// Plain-text bass tab ("Copy Tab as Text"):
///
///     1                               2
///     G|--------------------------------|--------------------------------|
///     D|--------------------------------|--------0-------2---------------|
///     A|--------0-------0-------3-------|--------------------------------|
///     E|0-----------0-------------------|0-------------------------------|
public enum ASCIITabRenderer {
    public static func render(_ document: TabDocument, barsPerLine: Int = 4, includeHeader: Bool = true) -> String {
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
        let steps = document.stepsPerBar

        var start = 0
        while start < document.measures.count {
            let bars = Array(document.measures[start..<min(start + barsPerLine, document.measures.count)])
            start += barsPerLine
            // Two characters per 16th, three if this line has any two-digit fret.
            let cell = bars.contains { $0.events.contains { $0.fret >= 10 } } ? 3 : 2
            let barWidth = steps * cell

            var numbers = String(repeating: " ", count: nameWidth + 1)
            for bar in bars {
                let label = bar.number > 0 ? String(bar.number) : ""
                numbers += label.padding(toLength: barWidth + 1, withPad: " ", startingAt: 0)
            }
            output.append(numbers.trimmingCharacters(in: .whitespaces).isEmpty ? "" : numbers.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))

            for string in stride(from: tuning.stringCount - 1, through: 0, by: -1) {
                var line = names[string].padding(toLength: nameWidth, withPad: " ", startingAt: 0) + "|"
                for bar in bars {
                    var cells = [Character](repeating: "-", count: barWidth)
                    for event in bar.events where event.string == string {
                        let text = Array(String(event.fret))
                        let offset = event.step * cell
                        for (i, character) in text.enumerated() where offset + i < cells.count {
                            cells[offset + i] = character
                        }
                    }
                    line += String(cells) + "|"
                }
                output.append(line)
            }
            output.append("")
        }
        return output.joined(separator: "\n")
    }
}
