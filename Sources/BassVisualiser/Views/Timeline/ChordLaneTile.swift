import BassCore
import SwiftUI

/// Chord symbols (Chordino-style detection) along the timeline, above the heatmap.
struct ChordLaneTile: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let geometry: TimelineGeometry

    var body: some View {
        let frame = geometry.tileFrame(index)
        let range = geometry.tileTimeRange(index)
        let chords = model.displayChords.filter { $0.end > range.lowerBound - 1 && $0.start < range.upperBound + 1 }

        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            for chord in chords {
                let x0 = geometry.x(chord.start) - frame.x, x1 = geometry.x(chord.end) - frame.x
                let rect = CGRect(x: x0 + 1, y: 2, width: max(x1 - x0 - 2, 1), height: size.height - 4)
                let path = Path(roundedRect: rect, cornerRadius: 4)
                context.fill(path, with: .color(Theme.chordFill))
                context.stroke(path, with: .color(Theme.chordStroke), lineWidth: 0.75)
                let label = context.resolve(Text(chord.name).font(.system(size: 11, weight: .semibold)))
                if label.measure(in: size).width + 6 < rect.width {
                    context.draw(label, at: CGPoint(x: rect.minX + 4, y: rect.midY), anchor: .leading)
                }
            }
        }
        .help("Detected chords")
    }
}
