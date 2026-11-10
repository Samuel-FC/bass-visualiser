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

    public init(
        id: UUID = UUID(),
        midi: Int,
        start: Double,
        end: Double,
        confidence: Float = 1,
        velocity: Float = 1,
        position: FretPosition? = nil,
        isPositionLocked: Bool = false
    ) {
        self.id = id
        self.midi = midi
        self.start = start
        self.end = end
        self.confidence = confidence
        self.velocity = velocity
        self.position = position
        self.isPositionLocked = isPositionLocked
    }

    public var duration: Double { end - start }
}
