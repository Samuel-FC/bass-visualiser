import Foundation

/// How the tab places notes on the neck.
public enum FingeringStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Lowest frets first (open strings welcome), small hand movements.
    case lowestFrets
    /// Pick a hand position and stay in it; frets 0–12 all fine, fewer open strings.
    case position
    /// Like position playing, but strongly prefers the E and A strings (fat tone).
    case thickStrings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lowestFrets: "Lowest frets"
        case .position: "Position playing"
        case .thickStrings: "Prefer E/A strings"
        }
    }
}

/// Chooses a playable (string, fret) for every note so that the line sits where the chosen
/// `FingeringStyle` wants it and the fretting hand moves as little as possible.
/// A Viterbi search over each note's candidate positions.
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
        /// Extra cost per note on each string (low → high), e.g. to prefer the E/A strings.
        public var stringBias: [Double] = [0, 0, 0, 0]
        /// Pull toward playing a recurring phrase the same way each time (0 disables; off by default
        /// because it didn't measurably improve agreement with published tabs).
        public var consistency: Double = 0

        public init() {}

        public static func preset(_ style: FingeringStyle) -> Parameters {
            var p = Parameters()
            switch style {
            case .lowestFrets:
                break
            case .position:
                p.fretCost = 0.015
                p.openStringCost = 0.35
                p.shiftCost = 1.3
                p.moveCost = 0.15
                p.stringCost = 0.2
                p.stringBias = [0, 0, 0.15, 0.3]
            case .thickStrings:
                p.fretCost = 0.02
                p.openStringCost = 0.2
                p.shiftCost = 1.1
                p.moveCost = 0.12
                p.stringCost = 0.15
                p.stringBias = [0, 0, 0.6, 1.2]
            }
            return p
        }
    }

    public var tuning: Tuning
    public var parameters: Parameters

    public init(tuning: Tuning = .standardBass, parameters: Parameters = .init()) {
        self.tuning = tuning
        self.parameters = parameters
    }

    public init(tuning: Tuning = .standardBass, style: FingeringStyle) {
        self.init(tuning: tuning, parameters: .preset(style))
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

        var choices = viterbi(notes: notes, candidates: candidates, playable: playable, preferred: [:])

        // Second pass: a phrase that recurs (same pitch followed by the same two pitches) should be
        // fingered the same way each time, as players do — pull each occurrence toward the majority.
        if parameters.consistency > 0 {
            var tally: [[Int]: [FretPosition: Int]] = [:]
            var keys: [Int: [Int]] = [:]
            for (k, index) in playable.enumerated() {
                let key = (0..<3).map { k + $0 < playable.count ? notes[playable[k + $0]].midi : -1 }
                keys[index] = key
                tally[key, default: [:]][choices[index]!, default: 0] += 1
            }
            var preferred: [Int: FretPosition] = [:]
            for (index, key) in keys {
                guard let counts = tally[key], counts.values.reduce(0, +) >= 2,
                      let majority = counts.max(by: { $0.value < $1.value })?.key
                else { continue }
                preferred[index] = majority
            }
            if !preferred.isEmpty {
                choices = viterbi(notes: notes, candidates: candidates, playable: playable, preferred: preferred)
            }
        }
        for index in notes.indices { notes[index].position = choices[index] }
        return notes
    }

    /// One Viterbi pass; `preferred` adds a consistency cost to every other position for those notes.
    private func viterbi(notes: [Note], candidates: [[FretPosition]], playable: [Int], preferred: [Int: FretPosition]) -> [Int: FretPosition] {
        func noteCost(_ index: Int, _ position: FretPosition) -> Double {
            var c = positionCost(position)
            if let target = preferred[index], target != position { c += parameters.consistency }
            return c
        }
        var cost: [Double] = candidates[playable[0]].map { noteCost(playable[0], $0) }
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
                next[j] += noteCost(playable[k], b)
            }
            cost = next
            back.append(pointers)
        }

        var result: [Int: FretPosition] = [:]
        var choice = cost.indices.min { cost[$0] < cost[$1] } ?? 0
        for k in stride(from: playable.count - 1, through: 0, by: -1) {
            result[playable[k]] = candidates[playable[k]][choice]
            choice = back[k][choice]
        }
        return result
    }

    func positionCost(_ position: FretPosition) -> Double {
        let p = parameters
        let bias = position.string < p.stringBias.count ? p.stringBias[position.string] : 0
        if position.fret == 0 { return p.openStringCost + bias }
        var c = p.fretCost * Double(position.fret) + bias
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
