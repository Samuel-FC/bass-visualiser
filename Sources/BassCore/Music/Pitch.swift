import Foundation

/// MIDI pitch helpers. A4 = MIDI 69 = 440 Hz, C4 = MIDI 60 (scientific pitch notation).
public enum Pitch {
    /// Bass analysis/display range: E1 (MIDI 28, ~41.2 Hz) … E4 (MIDI 64, ~329.6 Hz).
    public static let bassRange: ClosedRange<Int> = 28...64

    private static let sharpNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    private static let asciiNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    public static func frequency(midi: Double) -> Double {
        440.0 * pow(2.0, (midi - 69.0) / 12.0)
    }

    public static func frequency(midi: Int) -> Double {
        frequency(midi: Double(midi))
    }

    /// Fractional MIDI number for a frequency in Hz.
    public static func midi(frequency: Double) -> Double {
        69.0 + 12.0 * log2(frequency / 440.0)
    }

    /// Pitch class name, e.g. "E", "F♯" (or "F#" when `ascii` is true).
    public static func pitchClassName(midi: Int, ascii: Bool = false) -> String {
        let names = ascii ? asciiNames : sharpNames
        return names[((midi % 12) + 12) % 12]
    }

    /// Octave number in scientific pitch notation (MIDI 60 → 4).
    public static func octave(midi: Int) -> Int {
        Int((Double(midi) / 12.0).rounded(.down)) - 1
    }

    /// Full name, e.g. "E1", "F♯2".
    public static func name(midi: Int, ascii: Bool = false) -> String {
        "\(pitchClassName(midi: midi, ascii: ascii))\(octave(midi: midi))"
    }

    /// True for the white keys (used to shade the pitch axis like a piano roll).
    public static func isNatural(midi: Int) -> Bool {
        ![1, 3, 6, 8, 10].contains(((midi % 12) + 12) % 12)
    }
}
