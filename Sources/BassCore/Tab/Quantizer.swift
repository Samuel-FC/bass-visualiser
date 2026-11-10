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

    public static func quantize(_ notes: [Note], grid: TempoGrid) -> [Item] {
        var items: [Item] = []
        for note in notes.sorted(by: { $0.start < $1.start }) {
            let step = grid.nearestSixteenth(to: note.start)
            let end = max(step + 1, grid.nearestSixteenth(to: note.end))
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
