import Foundation

/// A constant-tempo musical grid anchored at a downbeat.
///
/// `bpm` counts beats of `beatUnit` (4 = quarter note, 8 = eighth note) per minute.
/// The finest grid resolution used throughout the app is the 16th note.
public struct TempoGrid: Hashable, Codable, Sendable {
    public var bpm: Double
    public var beatsPerBar: Int
    public var beatUnit: Int
    /// Time in seconds of bar 1, beat 1.
    public var downbeat: Double

    public init(bpm: Double = 120, beatsPerBar: Int = 4, beatUnit: Int = 4, downbeat: Double = 0) {
        self.bpm = bpm
        self.beatsPerBar = beatsPerBar
        self.beatUnit = beatUnit
        self.downbeat = downbeat
    }

    public static let bpmRange: ClosedRange<Double> = 30...300

    public var secondsPerBeat: Double { 60.0 / max(bpm, 1) }
    public var sixteenthsPerBeat: Int { max(1, 16 / max(beatUnit, 1)) }
    public var sixteenthsPerBar: Int { beatsPerBar * sixteenthsPerBeat }
    public var secondsPerSixteenth: Double { secondsPerBeat / Double(sixteenthsPerBeat) }
    public var secondsPerBar: Double { secondsPerBeat * Double(beatsPerBar) }

    public var timeSignatureLabel: String { "\(beatsPerBar)/\(beatUnit)" }

    /// Fractional number of 16ths since the downbeat (negative before it).
    public func sixteenth(at time: Double) -> Double {
        (time - downbeat) / secondsPerSixteenth
    }

    public func time(ofSixteenth index: Double) -> Double {
        downbeat + index * secondsPerSixteenth
    }

    /// Nearest 16th-grid index for a time.
    public func nearestSixteenth(to time: Double) -> Int {
        Int(sixteenth(at: time).rounded())
    }

    /// Bar index (0-based, may be negative before the downbeat) containing `time`.
    public func barIndex(at time: Double) -> Int {
        Int(floor((time - downbeat) / secondsPerBar))
    }

    public func time(ofBar bar: Int) -> Double {
        downbeat + Double(bar) * secondsPerBar
    }

    /// Human readable position "bar.beat" (1-based), e.g. "12.3".
    public func positionLabel(at time: Double) -> String {
        let beats = (time - downbeat) / secondsPerBeat
        let bar = Int(floor(beats / Double(beatsPerBar)))
        let beatInBar = Int(floor(beats)) - bar * beatsPerBar
        return "\(bar + 1).\(beatInBar + 1)"
    }

    public enum LineKind: Sendable { case bar, beat, sixteenth }

    public struct Line: Hashable, Sendable {
        public var time: Double
        public var kind: LineKind
        /// 0-based bar index for `.bar` lines.
        public var bar: Int
    }

    /// Grid lines intersecting `range` (seconds). `includeSixteenths` adds the finest subdivision.
    public func lines(in range: ClosedRange<Double>, includeSixteenths: Bool = false) -> [Line] {
        let step = includeSixteenths ? 1 : sixteenthsPerBeat
        let first = Int(floor(sixteenth(at: range.lowerBound) / Double(step))) * step
        let last = Int(ceil(sixteenth(at: range.upperBound)))
        guard last >= first else { return [] }
        var result: [Line] = []
        result.reserveCapacity((last - first) / step + 1)
        var index = first
        while index <= last {
            let t = time(ofSixteenth: Double(index))
            if range.contains(t) {
                let barLength = sixteenthsPerBar
                let bar = Int(floor(Double(index) / Double(barLength)))
                let kind: LineKind
                if index - bar * barLength == 0 {
                    kind = .bar
                } else if index % sixteenthsPerBeat == 0 {
                    kind = .beat
                } else {
                    kind = .sixteenth
                }
                result.append(Line(time: t, kind: kind, bar: bar))
            }
            index += step
        }
        return result
    }
}
