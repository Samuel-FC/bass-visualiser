import Foundation

/// Moves a transcription into another key the way a bass player would. Every note moves by the same
/// number of semitones. A note that would leave the bass range (below the open E string after transposing
/// down, say) is written an octave higher or lower instead, so the line stays playable.
///
/// `Note.octaveShift` remembers that octave, so going back to the original key restores every note exactly.
/// Transpositions count semitones relative to the recording (0 = the song's own key).
public enum Transposition {
    /// How far the song can be moved up or down, in semitones.
    public static let range: ClosedRange<Int> = -12...12

    /// Pitches a transposed note is kept inside: from the tuning's lowest open string up to the top of the
    /// displayed bass range.
    public static func playableRange(for tuning: Tuning) -> ClosedRange<Int> {
        let low = max(tuning.range.lowerBound, Pitch.bassRange.lowerBound)
        return low...max(low + 12, Pitch.bassRange.upperBound)
    }

    /// The notes moved from `old` to `new` semitones relative to the recording.
    ///
    /// Each note first goes back to its pitch in the original key (undoing its previous octave shift), then
    /// moves to the new key and into `playableRange(for:)`. A locked fingering stays on its string when the
    /// shifted fret exists there; otherwise the note is unlocked so the fret assigner can place it.
    /// Positions of unlocked notes are cleared: run `FretAssigner` afterwards.
    public static func retarget(_ notes: [Note], from old: Int, to new: Int, tuning: Tuning) -> [Note] {
        guard old != new else { return notes }
        let bounds = playableRange(for: tuning)
        return notes.map { note in
            var note = note
            let original = note.midi - 12 * note.octaveShift - old
            let target = original + new
            let shift = octavesToFit(target, in: bounds)
            let midi = target + 12 * shift
            let delta = midi - note.midi
            let keepsOctave = shift == note.octaveShift
            note.midi = midi
            note.octaveShift = shift
            if note.isPositionLocked, keepsOctave, let position = note.position,
               (0...tuning.maxFret).contains(position.fret + delta) {
                note.position = FretPosition(string: position.string, fret: position.fret + delta)
            } else {
                note.isPositionLocked = false
                note.position = nil
            }
            return note
        }
    }

    /// Octaves to add to `midi` so it lands inside `bounds` (0 when it already does).
    static func octavesToFit(_ midi: Int, in bounds: ClosedRange<Int>) -> Int {
        var shift = 0
        while midi + 12 * shift < bounds.lowerBound { shift += 1 }
        while midi + 12 * shift > bounds.upperBound { shift -= 1 }
        return shift
    }

    /// "0", "+2" or "−3" (with a real minus sign).
    public static func label(_ semitones: Int) -> String {
        semitones == 0 ? "0" : semitones > 0 ? "+\(semitones)" : "−\(-semitones)"
    }

    /// "Transposed +2 semitones", "Transposed −1 semitone"; nil when not transposed.
    public static func description(_ semitones: Int) -> String? {
        guard semitones != 0 else { return nil }
        return "Transposed \(label(semitones)) semitone\(abs(semitones) == 1 ? "" : "s")"
    }
}

public extension ChordLabel {
    /// The same chord `semitones` higher (lower when negative); "no chord" stays as it is.
    func transposed(by semitones: Int) -> ChordLabel {
        var chord = self
        chord.root = root.map { (($0 + semitones) % 12 + 12) % 12 }
        chord.bass = bass.map { (($0 + semitones) % 12 + 12) % 12 }
        return chord
    }
}
