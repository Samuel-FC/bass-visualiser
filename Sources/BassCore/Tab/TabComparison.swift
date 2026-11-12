import Foundation

/// How close a generated tab is to a reference (e.g. a published tab of the same song).
public struct TabScorecard: Sendable, CustomStringConvertible {
    /// Non-empty bars in the generated tab.
    public var detectedBars: Int
    /// Bars without any note between the first and last generated note.
    public var emptyBars: Int
    /// Mean F1 of (slot, pitch) against each bar's best-matching reference bar.
    public var meanBarF1: Double
    /// Same, ignoring rhythm (multiset of pitches per bar).
    public var meanPitchF1: Double
    public var exactBars: Int
    /// Bars with F1 ≥ 0.75.
    public var goodBars: Int
    /// Of the notes that match the reference (slot + pitch), how many use the same string and fret.
    public var placementAgreement: Double
    public var matchedNotes: Int
    /// Rhythm-independent: non-overlapping occurrences of the reference riff in the generated
    /// pitch sequence with ≥ 75 % identity, and the best identity found (exact pitch and pitch class).
    public var riffOccurrences: Int
    public var bestRiffIdentity: Double
    public var riffOccurrencesPitchClass: Int

    public var description: String {
        func pct(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }
        return """
        bars: \(detectedBars) with notes, \(emptyBars) empty in between
        bar match (slot+pitch): mean F1 \(pct(meanBarF1)) · good (≥75%) \(goodBars) · exact \(exactBars)
        bar match (pitch only): mean F1 \(pct(meanPitchF1))
        placement (same string/fret): \(pct(placementAgreement)) of \(matchedNotes) matched notes
        riff found: \(riffOccurrences)× (pitch class: \(riffOccurrencesPitchClass)×) · best identity \(pct(bestRiffIdentity))
        """
    }
}

public enum TabComparison {
    /// Scores the notes at the given grid and at every downbeat shift of one 8th up to a bar, to
    /// separate note accuracy from a wrongly placed bar 1. Returns the score at the grid as given,
    /// the best-aligned score and the shift (in 8ths) that produced it.
    public static func compareAllPhases(
        notes: [Note], grid: TempoGrid, tuning: Tuning, reference: [ParsedTabBar], riff: [Int]?
    ) -> (asIs: TabScorecard, best: TabScorecard, shiftInEighths: Int) {
        let eighth = grid.secondsPerBeat / Double(max(1, grid.sixteenthsPerBeat / 2))
        let shifts = grid.sixteenthsPerBar / 2
        var results: [(Int, TabScorecard)] = []
        for k in 0..<max(1, shifts) {
            var shifted = grid
            shifted.downbeat = grid.downbeat + Double(k) * eighth
            let document = TabDocument.make(title: "", notes: notes, grid: shifted, tuning: tuning)
            results.append((k, compare(document, reference: reference, riff: riff)))
        }
        let best = results.max { $0.1.meanBarF1 < $1.1.meanBarF1 } ?? results[0]
        return (results[0].1, best.1, best.0)
    }

    public static func compare(_ document: TabDocument, reference: [ParsedTabBar], riff: [Int]?) -> TabScorecard {
        let referenceBars = Array(Set(reference.filter { !$0.events.isEmpty }))
        let slots = referenceBars.first?.slotsPerBar ?? 8

        // Generated bars on the reference grid.
        struct Bar { var events: [(slot: Int, midi: Int, string: Int, fret: Int)] }
        let bars: [Bar] = document.measures.map { measure in
            Bar(events: measure.events.map { event in
                let slot = Int((Double(event.step) / Double(document.stepsPerBar) * Double(slots)).rounded())
                return (min(slot, slots - 1), event.midi, event.string, event.fret)
            })
        }
        let nonEmpty = bars.filter { !$0.events.isEmpty }

        var barF1 = 0.0, pitchF1 = 0.0
        var exact = 0, good = 0, matched = 0, samePlace = 0
        for bar in nonEmpty {
            var best = (f1: -1.0, ref: referenceBars.first)
            for ref in referenceBars {
                let f1 = f1Score(bar.events.map { "\($0.slot):\($0.midi)" }, ref.events.map { "\($0.slot):\($0.midi)" })
                if f1 > best.f1 { best = (f1, ref) }
            }
            var bestPitch = 0.0
            for ref in referenceBars {
                bestPitch = max(bestPitch, multisetF1(bar.events.map(\.midi), ref.events.map(\.midi)))
            }
            barF1 += max(best.f1, 0)
            pitchF1 += bestPitch
            if best.f1 >= 0.999 { exact += 1 }
            if best.f1 >= 0.75 { good += 1 }
            if let ref = best.ref {
                for event in bar.events {
                    guard let match = ref.events.first(where: { $0.slot == event.slot && $0.midi == event.midi }) else { continue }
                    matched += 1
                    if match.string == event.string && match.fret == event.fret { samePlace += 1 }
                }
            }
        }
        let count = Double(max(nonEmpty.count, 1))

        var emptyInside = 0
        if let first = bars.firstIndex(where: { !$0.events.isEmpty }), let last = bars.lastIndex(where: { !$0.events.isEmpty }) {
            emptyInside = bars[first...last].filter { $0.events.isEmpty }.count
        }

        let sequence = document.measures.flatMap { $0.events.map(\.midi) }
        let exactRiff = riff.map { findPhrase($0, in: sequence, equal: ==) } ?? (count: 0, best: 0)
        let classRiff = riff.map { findPhrase($0, in: sequence, equal: { $0 % 12 == $1 % 12 }) } ?? (count: 0, best: 0)

        return TabScorecard(
            detectedBars: nonEmpty.count,
            emptyBars: emptyInside,
            meanBarF1: barF1 / count,
            meanPitchF1: pitchF1 / count,
            exactBars: exact,
            goodBars: good,
            placementAgreement: matched == 0 ? 0 : Double(samePlace) / Double(matched),
            matchedNotes: matched,
            riffOccurrences: exactRiff.count,
            bestRiffIdentity: exactRiff.best,
            riffOccurrencesPitchClass: classRiff.count
        )
    }

    static func f1Score(_ a: [String], _ b: [String]) -> Double {
        let sa = Set(a), sb = Set(b)
        guard !sa.isEmpty || !sb.isEmpty else { return 1 }
        let hits = Double(sa.intersection(sb).count)
        guard hits > 0 else { return 0 }
        let p = hits / Double(sa.count), r = hits / Double(sb.count)
        return 2 * p * r / (p + r)
    }

    static func multisetF1(_ a: [Int], _ b: [Int]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1 : 0 }
        var counts: [Int: Int] = [:]
        for x in b { counts[x, default: 0] += 1 }
        var hits = 0
        for x in a where (counts[x] ?? 0) > 0 {
            hits += 1
            counts[x]! -= 1
        }
        guard hits > 0 else { return 0 }
        let p = Double(hits) / Double(a.count), r = Double(hits) / Double(b.count)
        return 2 * p * r / (p + r)
    }

    /// Greedy non-overlapping "fitting" alignments of `phrase` inside `sequence`
    /// (match +1, mismatch/gap −1); counts those with identity ≥ 0.75.
    static func findPhrase(_ phrase: [Int], in sequence: [Int], equal: (Int, Int) -> Bool) -> (count: Int, best: Double) {
        let m = phrase.count
        guard m > 0, sequence.count >= m / 2 else { return (0, 0) }
        let window = m + m / 3
        var candidates: [(start: Int, end: Int, identity: Double)] = []
        for start in 0..<sequence.count {
            let slice = Array(sequence[start..<min(sequence.count, start + window)])
            let (matches, used) = alignAnchored(phrase, slice, equal: equal)
            candidates.append((start, start + used, Double(matches) / Double(m)))
        }
        candidates.sort { $0.identity > $1.identity }
        var taken = [Bool](repeating: false, count: sequence.count)
        var count = 0
        for c in candidates where c.identity >= 0.75 {
            guard c.end > c.start, !(c.start..<c.end).contains(where: { taken[$0] }) else { continue }
            for i in c.start..<c.end { taken[i] = true }
            count += 1
        }
        return (count, candidates.first?.identity ?? 0)
    }

    /// Global alignment of the whole phrase against a prefix of `slice` (free end on the slice).
    /// Returns the number of matched positions and how much of the slice was consumed.
    private static func alignAnchored(_ phrase: [Int], _ slice: [Int], equal: (Int, Int) -> Bool) -> (Int, Int) {
        let m = phrase.count, n = slice.count
        guard n > 0 else { return (0, 0) }
        var score = [[Int]](repeating: [Int](repeating: 0, count: n + 1), count: m + 1)
        var hits = [[Int]](repeating: [Int](repeating: 0, count: n + 1), count: m + 1)
        for i in 1...m { score[i][0] = -i }
        for j in 1...n { score[0][j] = -j }
        for i in 1...m {
            for j in 1...n {
                let isMatch = equal(phrase[i - 1], slice[j - 1])
                let diagonal = score[i - 1][j - 1] + (isMatch ? 1 : -1)
                let up = score[i - 1][j] - 1
                let left = score[i][j - 1] - 1
                if diagonal >= up && diagonal >= left {
                    score[i][j] = diagonal
                    hits[i][j] = hits[i - 1][j - 1] + (isMatch ? 1 : 0)
                } else if up >= left {
                    score[i][j] = up
                    hits[i][j] = hits[i - 1][j]
                } else {
                    score[i][j] = left
                    hits[i][j] = hits[i][j - 1]
                }
            }
        }
        // Free end on the slice: best column in the last row.
        var bestJ = 1
        for j in 1...n where score[m][j] > score[m][bestJ] { bestJ = j }
        return (hits[m][bestJ], bestJ)
    }
}
