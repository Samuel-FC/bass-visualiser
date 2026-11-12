import Foundation

/// One bar of a parsed ASCII tab.
public struct ParsedTabBar: Sendable, Hashable {
    public struct Event: Sendable, Hashable {
        /// Grid position inside the bar (0 ..< slotsPerBar).
        public var slot: Int
        public var string: Int
        public var fret: Int
        public var midi: Int
        /// Articulation written before the number: h (hammer-on), p (pull-off), / or \ (slide).
        public var technique: Character?
    }

    public var slotsPerBar: Int
    public var events: [Event]
}

/// Reads standard 4-line ASCII bass tab, e.g.
///
///     G|-----------------|          (reference style: one leading dash, 2 characters per 8th)
///     D|---4-5-6---------|
///     A|-----------6---4-|
///     E|-------------4---|
///
/// Lines that aren't tab (titles, counting rows, comments) are ignored. Two-digit frets that start on
/// an off-grid column are treated as right-aligned to the grid (the common "11h13" convention).
public enum TabParser {
    public static func parse(_ text: String, tuning: Tuning = .standardBass, slotsPerBar fixedSlots: Int? = nil) -> [ParsedTabBar] {
        let names = Set(["E", "A", "D", "G", "B", "C", "F", "e", "a", "d", "g", "b", "c", "f"])
        var bars: [ParsedTabBar] = []
        var block: [String] = []

        func flush() {
            defer { block.removeAll() }
            guard block.count == tuning.stringCount else { return }
            // Bar segments per line; top line = highest string.
            let segments = block.map { line -> [String] in
                guard let bar = line.firstIndex(of: "|") else { return [] }
                let body = line[line.index(after: bar)...]
                return body.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            }
            let barCount = segments.map(\.count).min() ?? 0
            for b in 0..<barCount {
                let width = segments.map { $0[b].count }.max() ?? 0
                guard width >= 2 else { continue }
                let slots = fixedSlots ?? (width % 2 == 1 ? (width - 1) / 2 : width / 2)
                let leading = fixedSlots == nil && width % 2 == 1 ? 1 : 0
                let cell = Double(width - leading) / Double(max(slots, 1))
                var events: [ParsedTabBar.Event] = []
                for (lineIndex, lineSegments) in segments.enumerated() {
                    let string = tuning.stringCount - 1 - lineIndex
                    let characters = Array(lineSegments[b])
                    var i = 0
                    while i < characters.count {
                        guard characters[i].isNumber else { i += 1; continue }
                        var j = i
                        while j + 1 < characters.count, characters[j + 1].isNumber { j += 1 }
                        guard let fret = Int(String(characters[i...j])) else { i = j + 1; continue }
                        // Grid column: start column if it's on the grid, else right-align the last digit.
                        let startOnGrid = (Double(i - leading) / cell).truncatingRemainder(dividingBy: 1) == 0
                        let column = startOnGrid ? i : j
                        let slot = min(max(Int((Double(column - leading) / cell).rounded(.down)), 0), slots - 1)
                        let technique: Character? = i > 0 && "hp/\\~".contains(characters[i - 1]) ? characters[i - 1] : nil
                        events.append(.init(
                            slot: slot, string: string, fret: fret,
                            midi: tuning.openStrings[string] + fret, technique: technique
                        ))
                        i = j + 1
                    }
                }
                events.sort { ($0.slot, $0.string) < ($1.slot, $1.string) }
                bars.append(ParsedTabBar(slotsPerBar: slots, events: events))
            }
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let bar = line.firstIndex(of: "|"),
               names.contains(line[..<bar].trimmingCharacters(in: .whitespaces)),
               !line.hasPrefix("#") {
                block.append(line)
                if block.count == tuning.stringCount { flush() }
            } else {
                block.removeAll()
            }
        }
        return bars
    }

    /// A characteristic phrase to search for, from a comment line in the tab file:
    /// `# riff-bars: 1-7` (the pitches of those parsed bars, 1-based) or `# riff: 42 37 39 …` (MIDI).
    public static func phrase(in text: String, tuning: Tuning = .standardBass) -> [Int]? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# riff-bars:") {
                let range = trimmed.dropFirst("# riff-bars:".count).trimmingCharacters(in: .whitespaces).split(separator: "-").compactMap { Int($0) }
                guard let first = range.first, let last = range.last, first >= 1, last >= first else { return nil }
                let bars = parse(text, tuning: tuning)
                guard last <= bars.count else { return nil }
                return bars[(first - 1)..<last].flatMap { $0.events.map(\.midi) }
            }
            if trimmed.hasPrefix("# riff:") {
                let numbers = trimmed.dropFirst("# riff:".count).split(separator: " ").compactMap { Int($0) }
                return numbers.isEmpty ? nil : numbers
            }
        }
        return nil
    }
}
