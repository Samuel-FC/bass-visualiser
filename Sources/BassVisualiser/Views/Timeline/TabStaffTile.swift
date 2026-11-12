import BassCore
import SwiftUI

/// One tile of the time-aligned 4-string tab staff.
/// Click a fret number to select its note; drag it to another string to re-finger (and lock) it.
struct TabStaffTile: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let geometry: TimelineGeometry

    var body: some View {
        let frame = geometry.tileFrame(index)
        let range = geometry.tileTimeRange(index)
        let grid = model.grid
        let metrics = TabStaffMetrics(stringCount: model.tuning.stringCount)
        let notes = model.notes(overlapping: range, margin: 0.3)
        let selectedID = model.selectedNoteID

        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.tabBackground))
            for string in 0..<metrics.stringCount {
                let y = metrics.y(string: string)
                context.fill(Path(CGRect(x: 0, y: y - 0.5, width: size.width, height: 1)), with: .color(Theme.tabLine))
            }
            let top = metrics.y(string: metrics.stringCount - 1)
            let bottom = metrics.y(string: 0)
            for line in grid.lines(in: range) where line.kind == .bar {
                let x = geometry.x(line.time) - frame.x
                context.fill(Path(CGRect(x: x - 0.5, y: top, width: 1, height: bottom - top)), with: .color(.primary.opacity(0.7)))
            }
            for note in notes {
                guard let position = note.position else { continue }
                let x = geometry.x(note.start) - frame.x
                let y = metrics.y(string: position.string)
                let isSelected = note.id == selectedID
                let colour: Color = isSelected ? Theme.selectedNote : (note.isPositionLocked ? Theme.lockedFret : .primary)
                let label = Text("\(position.fret)")
                    .font(.system(size: 12, weight: isSelected ? .bold : .semibold).monospacedDigit())
                    .foregroundStyle(colour)
                let resolved = context.resolve(label)
                let textSize = resolved.measure(in: size)
                let box = CGRect(x: x - 2, y: y - textSize.height / 2, width: textSize.width + 4, height: textSize.height)
                context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(isSelected ? Theme.selectedNote.opacity(0.18) : Theme.tabBackground))
                context.draw(resolved, at: CGPoint(x: x, y: y), anchor: .leading)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onEnded { value in
                    handleDrag(value, tileX: frame.x, metrics: metrics)
                }
        )
    }

    private func hitTest(_ point: CGPoint, tileX: CGFloat, metrics: TabStaffMetrics) -> Note? {
        let time = geometry.time(atX: tileX + point.x)
        let string = metrics.string(atY: point.y)
        guard abs(metrics.y(string: string) - point.y) <= metrics.lineSpacing / 2 else { return nil }
        let candidates = model.notes(overlapping: (time - 1)...(time + 0.2)).filter { $0.position?.string == string }
        return candidates
            .filter { note in
                let x = geometry.x(note.start) - tileX
                let width: CGFloat = (note.position?.fret ?? 0) >= 10 ? 16 : 9
                return point.x >= x - 4 && point.x <= x + width + 4
            }
            .min { abs(geometry.x($0.start) - tileX - point.x) < abs(geometry.x($1.start) - tileX - point.x) }
    }

    private func handleDrag(_ value: DragGesture.Value, tileX: CGFloat, metrics: TabStaffMetrics) {
        if let note = hitTest(value.startLocation, tileX: tileX, metrics: metrics) {
            let target = metrics.string(atY: value.location.y)
            if abs(value.translation.height) > metrics.lineSpacing / 2, target != note.position?.string {
                model.select(note.id)
                model.moveNote(note.id, toString: target)
            } else {
                model.select(note.id)
            }
        } else if abs(value.translation.width) < 3, abs(value.translation.height) < 3 {
            model.select(nil)
            model.playback.seek(to: geometry.time(atX: tileX + value.location.x))
        }
    }
}

/// Fixed left column: pitch names next to the heatmap, string names next to the tab.
struct TimelineGutter: View {
    @Environment(AppModel.self) private var model
    let geometry: TimelineGeometry

    var body: some View {
        VStack(spacing: 0) {
            Text(model.rulerShowsBars ? "bar" : "time")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(height: Theme.rulerHeight)
                .background(Color(nsColor: .windowBackgroundColor))
            Text("chords")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(height: Theme.chordLaneHeight)
                .background(Color(nsColor: .windowBackgroundColor))
            PitchAxis(geometry: geometry, chroma: model.heatmapMode == .bassChroma)
                .frame(height: geometry.heatmapHeight)
            Divider()
            StringLabels(tuning: model.tuning)
                .frame(height: Theme.tabHeight)
        }
    }
}

private struct PitchAxis: View {
    let geometry: TimelineGeometry
    var chroma = false

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            if chroma {
                // 12 pitch-class rows, C at the bottom.
                let row = size.height / 12
                for pc in 0..<12 {
                    let centre = size.height - (CGFloat(pc) + 0.5) * row
                    if !Pitch.isNatural(midi: pc) {
                        context.fill(Path(CGRect(x: size.width * 0.55, y: centre - row / 2, width: size.width * 0.45, height: row)), with: .color(.primary.opacity(0.08)))
                    }
                    context.draw(
                        Text(Pitch.pitchClassName(midi: pc)).font(.system(size: min(11, row * 0.6), weight: .semibold)).foregroundStyle(.secondary),
                        at: CGPoint(x: size.width - 6, y: centre), anchor: .trailing
                    )
                }
                return
            }
            let rowHeight = geometry.rowHeight
            for midi in geometry.lowMidi...geometry.highMidi {
                let centre = geometry.y(midi: Double(midi))
                if !Pitch.isNatural(midi: midi) {
                    // Piano-roll style shading for sharps.
                    context.fill(
                        Path(CGRect(x: size.width * 0.55, y: centre - rowHeight / 2, width: size.width * 0.45, height: rowHeight)),
                        with: .color(.primary.opacity(0.08))
                    )
                }
                let isE = midi % 12 == 4
                let showLabel = isE || (Pitch.isNatural(midi: midi) && rowHeight >= 11)
                if showLabel {
                    context.draw(
                        Text(Pitch.name(midi: midi))
                            .font(.system(size: min(10, rowHeight * 0.9), weight: isE ? .bold : .regular).monospacedDigit())
                            .foregroundStyle(isE ? Color.primary : Color.secondary),
                        at: CGPoint(x: size.width - 6, y: centre),
                        anchor: .trailing
                    )
                }
            }
        }
    }
}

private struct StringLabels: View {
    let tuning: Tuning

    var body: some View {
        let metrics = TabStaffMetrics(stringCount: tuning.stringCount)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.tabBackground))
            for (string, name) in tuning.stringNames.enumerated() {
                context.draw(
                    Text(name).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary),
                    at: CGPoint(x: size.width - 10, y: metrics.y(string: string)),
                    anchor: .trailing
                )
            }
        }
    }
}
