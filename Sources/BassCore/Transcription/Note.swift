import Foundation

/// A detected (or user-drawn) bass note. Times are in seconds from the start of the file.
public struct Note: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var midi: Int
    public var start: Double
    public var end: Double
    /// 0…1, how strongly the analysis believed in this note (user-drawn notes get 1).
    public var confidence: Float
    /// 0…1, relative loudness.
    public var velocity: Float
    /// Fretboard position chosen by the fret assigner (or by the user).
    public var position: FretPosition?
    /// When true the fret assigner keeps `position` as a fixed constraint.
    public var isPositionLocked: Bool
    /// Octaves the note was moved to stay on the bass after transposing the song (+1 = written an octave
    /// higher than the transposed pitch). See `Transposition`.
    public var octaveShift: Int

    public init(
        id: UUID = UUID(),
        midi: Int,
        start: Double,
        end: Double,
        confidence: Float = 1,
        velocity: Float = 1,
        position: FretPosition? = nil,
        isPositionLocked: Bool = false,
        octaveShift: Int = 0
    ) {
        self.id = id
        self.midi = midi
        self.start = start
        self.end = end
        self.confidence = confidence
        self.velocity = velocity
        self.position = position
        self.isPositionLocked = isPositionLocked
        self.octaveShift = octaveShift
    }

    public var duration: Double { end - start }

    private enum CodingKeys: String, CodingKey {
        case id, midi, start, end, confidence, velocity, position, isPositionLocked, octaveShift
    }

    /// Fields added after the first release are optional, so transcripts saved by older builds still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        midi = try container.decode(Int.self, forKey: .midi)
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        confidence = try container.decode(Float.self, forKey: .confidence)
        velocity = try container.decode(Float.self, forKey: .velocity)
        position = try container.decodeIfPresent(FretPosition.self, forKey: .position)
        isPositionLocked = try container.decodeIfPresent(Bool.self, forKey: .isPositionLocked) ?? false
        octaveShift = try container.decodeIfPresent(Int.self, forKey: .octaveShift) ?? 0
    }
}
