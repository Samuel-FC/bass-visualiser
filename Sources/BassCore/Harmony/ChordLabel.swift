import Foundation

/// A chord sounding from `start` to `end` (seconds), e.g. "F#", "C#/F", "D#m7", or "N" (no chord).
public struct ChordLabel: Sendable, Hashable, Codable {
    public enum Quality: String, Sendable, Codable, CaseIterable {
        case major = "", minor = "m", dominant7 = "7", major7 = "maj7", minor7 = "m7", diminished = "dim", suspended4 = "sus4"

        /// Intervals (semitones above the root).
        public var intervals: [Int] {
            switch self {
            case .major: [0, 4, 7]
            case .minor: [0, 3, 7]
            case .dominant7: [0, 4, 7, 10]
            case .major7: [0, 4, 7, 11]
            case .minor7: [0, 3, 7, 10]
            case .diminished: [0, 3, 6]
            case .suspended4: [0, 5, 7]
            }
        }
    }

    public var start: Double
    public var end: Double
    /// Pitch class of the root (0 = C), nil for "no chord".
    public var root: Int?
    public var quality: Quality
    /// Pitch class of the bass note when it isn't the root (slash chord).
    public var bass: Int?

    public init(start: Double, end: Double, root: Int?, quality: Quality = .major, bass: Int? = nil) {
        self.start = start
        self.end = end
        self.root = root
        self.quality = quality
        self.bass = bass
    }

    public var isNoChord: Bool { root == nil }

    /// Pitch classes of the chord tones.
    public var pitchClasses: Set<Int> {
        guard let root else { return [] }
        var set = Set(quality.intervals.map { (root + $0) % 12 })
        if let bass { set.insert(bass) }
        return set
    }

    /// Chords worth showing to a player: drops "no chord" and flickers shorter than
    /// `minimumDuration` (analysis noise), and merges repeats.
    public static func forDisplay(_ chords: [ChordLabel], minimumDuration: Double) -> [ChordLabel] {
        var result: [ChordLabel] = []
        for chord in chords where chord.end - chord.start >= minimumDuration * 0.99 && !chord.isNoChord {
            if var last = result.last, last.name == chord.name {
                last.end = chord.end
                result[result.count - 1] = last
            } else {
                result.append(chord)
            }
        }
        return result
    }

    /// Sharp-spelled name, e.g. "F#", "C#/F", "D#m".
    public var name: String {
        guard let root else { return "N" }
        var text = Pitch.pitchClassName(midi: root, ascii: true) + quality.rawValue
        if let bass, bass != root { text += "/" + Pitch.pitchClassName(midi: bass, ascii: true) }
        return text
    }
}
