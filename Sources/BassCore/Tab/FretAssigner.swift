import Foundation

/// Chooses a playable (string, fret) for every note so that the line sits low on the neck and the
/// fretting hand moves as little as possible. A Viterbi search over each note's candidate positions.
public struct FretAssigner: Sendable {
    public struct Parameters: Sendable, Hashable, Codable {
        /// Cost per fret (prefers the low positions).
        public var fretCost: Double = 0.08
        /// Extra cost for frets above 12, plus `highFretSlope` per fret beyond.
        public var highFretPenalty: Double = 3
        public var highFretSlope: Double = 0.5
        /// Open strings are easy but slightly less flexible.
        public var openStringCost: Double = 0.05
        /// Frets the hand covers without shifting (index … pinky).
        public var handSpan: Int = 3
        /// Cost per fret of shift beyond the span.
        public var shiftCost: Double = 1.0
        /// Small cost per fret of any movement (keeps the hand near its spot).
        public var moveCost: Double = 0.1
        /// Cost per string crossed.
        public var stringCost: Double = 0.3

        public init() {}
    }

    public var tuning: Tuning
    public var parameters: Parameters

    public init(tuning: Tuning = .standardBass, parameters: Parameters = .init()) {
        self.tuning = tuning
        self.parameters = parameters
    }

    /// Returns the notes (sorted by start) with `position` filled in. Notes with `isPositionLocked` keep
    /// their position; unplayable notes get `nil`.
    public func assign(_ input: [Note]) -> [Note] {
        var notes = input.sorted { $0.start < $1.start }
        let candidates: [[FretPosition]] = notes.map { note in
            if note.isPositionLocked, let position = note.position, tuning.midi(at: position) == note.midi {
                return [position]
            }
            return tuning.positions(for: note.midi)
        }

        // Viterbi over playable notes only (unplayable ones are skipped and break nothing).
        let playable = notes.indices.filter { !candidates[$0].isEmpty }
        guard !playable.isEmpty else {
            for i in notes.indices { notes[i].position = nil }
            return notes
        }

        var cost: [Double] = candidates[playable[0]].map(positionCost)
        var back: [[Int]] = [Array(repeating: 0, count: cost.count)]
        for k in 1..<playable.count {
            let previous = notes[playable[k - 1]]
            let current = notes[playable[k]]
            let gap = max(0, current.start - previous.end)
            let relax = gap > 1.0 ? 0.2 : (gap > 0.25 ? 0.5 : 1.0)
            let from = candidates[playable[k - 1]]
            let to = candidates[playable[k]]
            var next = [Double](repeating: .infinity, count: to.count)
            var pointers = [Int](repeating: 0, count: to.count)
            for (j, b) in to.enumerated() {
                for (i, a) in from.enumerated() {
                    let c = cost[i] + relax * transitionCost(a, b)
                    if c < next[j] {
                        next[j] = c
                        pointers[j] = i
                    }
                }
                next[j] += positionCost(b)
            }
            cost = next
            back.append(pointers)
        }

        var choice = cost.indices.min { cost[$0] < cost[$1] } ?? 0
        for k in stride(from: playable.count - 1, through: 0, by: -1) {
            notes[playable[k]].position = candidates[playable[k]][choice]
            choice = back[k][choice]
        }
        for i in notes.indices where candidates[i].isEmpty { notes[i].position = nil }
        return notes
    }

    func positionCost(_ position: FretPosition) -> Double {
        let p = parameters
        if position.fret == 0 { return p.openStringCost }
        var c = p.fretCost * Double(position.fret)
        if position.fret > 12 {
            c += p.highFretPenalty + p.highFretSlope * Double(position.fret - 12)
        }
        return c
    }

    func transitionCost(_ a: FretPosition, _ b: FretPosition) -> Double {
        let p = parameters
        var c = p.stringCost * Double(abs(a.string - b.string))
        // Open strings don't move the fretting hand.
        if a.fret > 0, b.fret > 0 {
            let distance = abs(a.fret - b.fret)
            c += p.moveCost * Double(distance)
            c += p.shiftCost * Double(max(0, distance - p.handSpan))
        }
        return c
    }
}
