import Foundation

/// One fret number in a bar.
public struct TabEvent: Sendable, Hashable {
    public var noteID: UUID
    /// 16th position inside the bar (0 ..< stepsPerBar).
    public var step: Int
    public var length: Int
    public var string: Int
    public var fret: Int
    public var midi: Int
}

public struct TabMeasure: Sendable, Hashable, Identifiable {
    /// Bar index relative to the downbeat (0 = bar 1, negative = pickup).
    public var index: Int
    public var events: [TabEvent]

    public var id: Int { index }
    /// 1-based bar number shown to the user (≤ 0 for pickup bars).
    public var number: Int { index + 1 }
}

/// A quantised, bar-structured tab: the common model for the PDF and plain-text renderers.
public struct TabDocument: Sendable {
    public var title: String
    public var tuning: Tuning
    public var grid: TempoGrid
    public var measures: [TabMeasure]

    public var stepsPerBar: Int { grid.sixteenthsPerBar }

    public init(title: String, tuning: Tuning, grid: TempoGrid, measures: [TabMeasure]) {
        self.title = title
        self.tuning = tuning
        self.grid = grid
        self.measures = measures
    }

    /// Builds bars from notes that have a fret position. Empty bars between notes are kept.
    public static func make(title: String, notes: [Note], grid: TempoGrid, tuning: Tuning) -> TabDocument {
        let items = Quantizer.quantize(notes.filter { $0.position != nil }, grid: grid)
        let perBar = grid.sixteenthsPerBar
        guard let first = items.first, let last = items.last else {
            return TabDocument(title: title, tuning: tuning, grid: grid, measures: [])
        }
        func bar(of step: Int) -> Int { Int(floor(Double(step) / Double(perBar))) }

        var measures = (bar(of: first.step)...bar(of: last.step)).map { TabMeasure(index: $0, events: []) }
        let offset = bar(of: first.step)
        for item in items {
            guard let position = item.note.position else { continue }
            let barIndex = bar(of: item.step)
            measures[barIndex - offset].events.append(TabEvent(
                noteID: item.note.id,
                step: item.step - barIndex * perBar,
                length: item.length,
                string: position.string,
                fret: position.fret,
                midi: item.note.midi
            ))
        }
        return TabDocument(title: title, tuning: tuning, grid: grid, measures: measures)
    }

    /// Subtitle such as "Standard (E A D G) · ♩ = 112 · 4/4".
    public var subtitle: String {
        let bpm = grid.bpm.rounded() == grid.bpm ? String(Int(grid.bpm)) : String(format: "%.1f", grid.bpm)
        let note = grid.beatUnit == 8 ? "♪" : "♩"
        return "\(tuning.name) · \(note) = \(bpm) · \(grid.timeSignatureLabel)"
    }

    /// Splits bars into lines (systems): greedily fills `availableWidth` using each bar's natural width.
    public func lines(availableWidth: Double, naturalWidth: (TabMeasure) -> Double) -> [[TabMeasure]] {
        var lines: [[TabMeasure]] = []
        var current: [TabMeasure] = []
        var used = 0.0
        for measure in measures {
            let width = naturalWidth(measure)
            if !current.isEmpty, used + width > availableWidth {
                lines.append(current)
                current = []
                used = 0
            }
            current.append(measure)
            used += width
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// Smallest grid subdivision used in a bar: 1 = 16ths, 2 = 8ths, 4 = quarters, …
    public static func finestStride(of measure: TabMeasure, stepsPerBar: Int) -> Int {
        var stride = stepsPerBar
        for event in measure.events {
            while stride > 1, event.step % stride != 0 { stride /= 2 }
        }
        return max(1, stride)
    }
}
