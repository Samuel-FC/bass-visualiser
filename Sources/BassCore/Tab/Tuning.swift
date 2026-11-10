import Foundation

/// A position on the fretboard. `string` 0 is the lowest string (E on a standard bass).
public struct FretPosition: Hashable, Codable, Sendable {
    public var string: Int
    public var fret: Int

    public init(string: Int, fret: Int) {
        self.string = string
        self.fret = fret
    }
}

/// Open-string tuning, lowest string first.
public struct Tuning: Hashable, Codable, Sendable {
    public var name: String
    /// MIDI note numbers of the open strings, low → high.
    public var openStrings: [Int]
    public var maxFret: Int

    public init(name: String, openStrings: [Int], maxFret: Int = 20) {
        self.name = name
        self.openStrings = openStrings
        self.maxFret = maxFret
    }

    /// Standard 4-string bass: E1 A1 D2 G2.
    public static let standardBass = Tuning(name: "Standard (E A D G)", openStrings: [28, 33, 38, 43])

    public var stringCount: Int { openStrings.count }

    /// String labels low → high, e.g. ["E", "A", "D", "G"].
    public var stringNames: [String] {
        openStrings.map { Pitch.pitchClassName(midi: $0, ascii: true) }
    }

    public func midi(at position: FretPosition) -> Int {
        openStrings[position.string] + position.fret
    }

    /// Every playable position for a MIDI note, low string first.
    public func positions(for midi: Int) -> [FretPosition] {
        openStrings.enumerated().compactMap { index, open in
            let fret = midi - open
            return (0...maxFret).contains(fret) ? FretPosition(string: index, fret: fret) : nil
        }
    }

    /// Playable MIDI range for this tuning.
    public var range: ClosedRange<Int> {
        (openStrings.min() ?? 0)...((openStrings.max() ?? 0) + maxFret)
    }
}
