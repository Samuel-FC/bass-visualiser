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
    /// Grid resolution of the written tab: 1 = 16th notes, 2 = 8th notes.
    public var stepsPerSlot: Int
    /// Chord symbols to print above the bars, if known.
    public var chords: [ChordLabel]
    /// Semitones the song was transposed from the recording (shown in the subtitle).
    public var transposition: Int

    public var stepsPerBar: Int { grid.sixteenthsPerBar }
    public var slotsPerBar: Int { stepsPerBar / max(1, stepsPerSlot) }

    public init(
        title: String, tuning: Tuning, grid: TempoGrid, measures: [TabMeasure], stepsPerSlot: Int = 1,
        chords: [ChordLabel] = [], transposition: Int = 0
    ) {
        self.title = title
        self.tuning = tuning
        self.grid = grid
        self.measures = measures
        self.stepsPerSlot = stepsPerSlot
        self.chords = chords
        self.transposition = transposition
    }

    public enum Resolution: String, Sendable, Codable, CaseIterable {
        /// 8ths when (almost) nothing needs a 16th, like most published bass tabs.
        case automatic, eighths, sixteenths
    }

    /// Builds bars from notes that have a fret position. Empty bars between notes are kept.
    public static func make(
        title: String, notes: [Note], grid: TempoGrid, tuning: Tuning,
        resolution: Resolution = .automatic, chords: [ChordLabel] = [], transposition: Int = 0
    ) -> TabDocument {
        let playable = notes.filter { $0.position != nil }
        var stepsPerSlot = resolution == .eighths ? 2 : 1
        var items = Quantizer.quantize(playable, grid: grid, stepsPerSlot: stepsPerSlot)
        if resolution == .automatic, !items.isEmpty {
            let offBeat = items.filter { $0.step % 2 != 0 }.count
            if Double(offBeat) / Double(items.count) < 0.12 {
                stepsPerSlot = 2
                items = Quantizer.quantize(playable, grid: grid, stepsPerSlot: 2)
            }
        }
        let perBar = grid.sixteenthsPerBar
        guard let first = items.first, let last = items.last else {
            return TabDocument(
                title: title, tuning: tuning, grid: grid, measures: [], stepsPerSlot: stepsPerSlot,
                chords: chords, transposition: transposition
            )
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
        return TabDocument(
            title: title, tuning: tuning, grid: grid, measures: measures, stepsPerSlot: stepsPerSlot,
            chords: chords, transposition: transposition
        )
    }

    /// Chords to print over the tab: flickers shorter than a beat are dropped (they're analysis noise,
    /// not something a player reads) and repeats merged.
    public var displayChords: [ChordLabel] {
        ChordLabel.forDisplay(chords, minimumDuration: grid.secondsPerBeat)
    }

    /// Chord changes inside a bar, with their 16th position. `includeCurrent` also returns the chord
    /// already sounding at the bar line (used at the start of each printed line, for orientation).
    public func chords(in measure: TabMeasure, includeCurrent: Bool = false) -> [(step: Int, name: String)] {
        let display = displayChords
        let barStart = grid.time(ofBar: measure.index)
        let barEnd = barStart + grid.secondsPerBar
        var result: [(Int, String)] = []
        var previous: String? = display.last(where: { $0.start <= barStart + 1e-6 && $0.end > barStart })?.name
        if let starting = display.first(where: { abs($0.start - barStart) <= 1e-6 }) {
            result.append((0, starting.name)) // a change exactly on the bar line
            previous = starting.name
        } else if includeCurrent, let previous {
            result.append((0, previous))
        }
        for chord in display where chord.start > barStart + 1e-6 && chord.start < barEnd - 1e-6 {
            guard chord.name != previous else { continue }
            let step = min(stepsPerBar - 1, max(0, Int(((chord.start - barStart) / grid.secondsPerSixteenth).rounded())))
            result.append((step, chord.name))
            previous = chord.name
        }
        return result
    }

    /// Subtitle such as "Standard (E A D G) · ♩ = 112 · 4/4", plus "· Transposed +2 semitones" when transposed.
    public var subtitle: String {
        let bpm = grid.bpm.rounded() == grid.bpm ? String(Int(grid.bpm)) : String(format: "%.1f", grid.bpm)
        let note = grid.beatUnit == 8 ? "♪" : "♩"
        var text = "\(tuning.name) · \(note) = \(bpm) · \(grid.timeSignatureLabel)"
        if let transposed = Transposition.description(transposition) { text += " · " + transposed }
        return text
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
