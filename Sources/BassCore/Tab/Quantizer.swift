import Foundation

/// Snaps notes to the 16th-note grid and keeps the line monophonic.
public enum Quantizer {
    public struct Item: Sendable, Hashable {
        public var note: Note
        /// 16th index relative to the grid's downbeat (negative before bar 1).
        public var step: Int
        /// Length in 16ths (≥ 1).
        public var length: Int
    }

    /// - Parameter stepsPerSlot: 1 snaps to 16ths, 2 to 8ths (steps are still counted in 16ths).
    public static func quantize(_ notes: [Note], grid: TempoGrid, stepsPerSlot: Int = 1) -> [Item] {
        let unit = Double(max(1, stepsPerSlot))
        func snap(_ time: Double) -> Int { Int((grid.sixteenth(at: time) / unit).rounded()) * Int(unit) }
        var items: [Item] = []
        for note in notes.sorted(by: { $0.start < $1.start }) {
            let step = snap(note.start)
            let end = max(step + Int(unit), snap(note.end))
            let item = Item(note: note, step: step, length: end - step)
            if let last = items.last, last.step == step {
                // Two notes on the same 16th: keep the stronger one.
                if item.note.confidence * item.note.velocity > last.note.confidence * last.note.velocity {
                    items[items.count - 1] = item
                }
                continue
            }
            if let last = items.last, last.step + last.length > step {
                items[items.count - 1].length = step - last.step
            }
            items.append(item)
        }
        return items
    }
}
