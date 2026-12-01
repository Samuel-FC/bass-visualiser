import AppKit
import BassCore
import SwiftUI

/// One tile of the pitch heatmap with the beat grid and the editable note overlay.
///
/// Select tool: click a note to select it, drag its body to move (time + pitch), drag its edges to
/// resize, click empty space to move the playhead. Draw tool (or ⌥-drag): drag to draw a new note.
struct HeatmapTile: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let geometry: TimelineGeometry
    @State private var drag: DragState?

    private enum DragKind { case move, resizeStart, resizeEnd, draw, scrub }

    private struct DragState {
        var kind: DragKind
        var noteID: Note.ID?
        var original: Note?
        var anchorTime: Double
        var anchorMidi: Int
    }

    var body: some View {
        let frame = geometry.tileFrame(index)
        let range = geometry.tileTimeRange(index)
        let grid = model.grid
        let showGrid = model.showGrid
        let notes = model.showNotes ? model.notes(overlapping: range, margin: 0.05) : []
        let selectedID = model.selectedNoteID
        let image = model.heatmapImage
        let hop = model.heatmapHop
        let smooth = model.heatmapMode == .spectrum
        let chroma = model.heatmapMode == .bassChroma
        // The chroma image is rebuilt in the new key; the pitch views move their image instead.
        let pitchShift = chroma ? 0 : model.transposition

        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.heatmapBackground))
            if let image {
                drawHeatmap(image, hop: hop, smooth: smooth, semitones: pitchShift, context: context, size: size, range: range, tileX: frame.x)
            }
            drawPitchLines(context: context, size: size, chroma: chroma)
            if showGrid {
                drawGrid(context: context, size: size, range: range, tileX: frame.x, grid: grid)
            }
            drawNotes(context: context, size: size, notes: notes, tileX: frame.x, selectedID: selectedID, chroma: chroma)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in dragChanged(value, tileX: frame.x) }
                .onEnded { value in dragEnded(value) }
        )
        .onContinuousHover { phase in
            updateCursor(phase, tileX: frame.x)
        }
    }

    // MARK: - Interaction

    private func hitTest(_ point: CGPoint, tileX: CGFloat) -> (Note, DragKind)? {
        // Editing works on the pitch views; the chroma view folds octaves, so it's read-only.
        guard model.showNotes, model.heatmapMode != .bassChroma else { return nil }
        let x = tileX + point.x
        let time = geometry.time(atX: x)
        let slack = geometry.time(atX: 4)
        let candidates = model.notes(overlapping: (time - slack)...(time + slack))
        let rowTolerance = max(geometry.rowHeight * 0.6, 5)
        guard let note = candidates
            .filter({ abs(geometry.y(midi: Double($0.midi)) - point.y) <= rowTolerance })
            .min(by: { abs(geometry.y(midi: Double($0.midi)) - point.y) < abs(geometry.y(midi: Double($1.midi)) - point.y) })
        else { return nil }
        let startX = geometry.x(note.start), endX = geometry.x(note.end)
        let edge: CGFloat = min(6, (endX - startX) / 3)
        if abs(x - startX) <= edge { return (note, .resizeStart) }
        if abs(x - endX) <= edge { return (note, .resizeEnd) }
        return (note, .move)
    }

    private func dragChanged(_ value: DragGesture.Value, tileX: CGFloat) {
        if drag == nil {
            drag = beginDrag(at: value.startLocation, tileX: tileX)
        }
        guard var state = drag else { return }
        let dt = geometry.time(atX: value.translation.width)
        let time = geometry.time(atX: tileX + value.location.x)

        switch state.kind {
        case .scrub:
            model.playback.seek(to: max(0, time))
        case .move:
            guard let original = state.original, let id = state.noteID else { return }
            let semitones = -Int((value.translation.height / max(geometry.rowHeight, 1)).rounded())
            let midi = min(max(original.midi + semitones, model.editableMidiRange.lowerBound), model.editableMidiRange.upperBound)
            let shift = max(dt, -original.start)
            model.updateNote(id) { note in
                note.start = original.start + shift
                note.end = original.end + shift
                if note.midi != midi {
                    note.midi = midi
                    note.isPositionLocked = false
                    note.position = nil
                }
            }
        case .resizeStart:
            guard let original = state.original, let id = state.noteID else { return }
            model.updateNote(id) { $0.start = max(0, min(original.start + dt, original.end - 0.03)) }
        case .resizeEnd:
            guard let original = state.original, let id = state.noteID else { return }
            model.updateNote(id) { $0.end = max(original.end + dt, original.start + 0.03) }
        case .draw:
            let start = min(state.anchorTime, time), end = max(state.anchorTime, time)
            if let id = state.noteID {
                model.updateNote(id) { note in
                    note.start = max(0, start)
                    note.end = end
                }
            } else if abs(value.translation.width) > 3 {
                state.noteID = model.insertDrawnNote(midi: state.anchorMidi, start: max(0, start), end: end)
                drag = state
            }
        }
    }

    private func beginDrag(at point: CGPoint, tileX: CGFloat) -> DragState {
        let time = geometry.time(atX: tileX + point.x)
        let midi = Int(geometry.midi(atY: point.y).rounded())
        let wantsDraw = (model.tool == .draw || NSEvent.modifierFlags.contains(.option)) && model.heatmapMode != .bassChroma

        if !wantsDraw, let (note, kind) = hitTest(point, tileX: tileX) {
            model.select(note.id)
            model.beginInteractiveEdit()
            return DragState(kind: kind, noteID: note.id, original: note, anchorTime: time, anchorMidi: note.midi)
        }
        if wantsDraw {
            model.beginInteractiveEdit()
            let clamped = min(max(midi, model.editableMidiRange.lowerBound), model.editableMidiRange.upperBound)
            return DragState(kind: .draw, noteID: nil, original: nil, anchorTime: time, anchorMidi: clamped)
        }
        model.select(nil)
        model.playback.seek(to: max(0, time))
        return DragState(kind: .scrub, noteID: nil, original: nil, anchorTime: time, anchorMidi: midi)
    }

    private func dragEnded(_ value: DragGesture.Value) {
        defer { drag = nil }
        guard let state = drag else { return }
        switch state.kind {
        case .move: model.endInteractiveEdit("Move Note")
        case .resizeStart, .resizeEnd: model.endInteractiveEdit("Resize Note")
        case .draw: model.endInteractiveEdit("Draw Note")
        case .scrub: break
        }
    }

    private func updateCursor(_ phase: HoverPhase, tileX: CGFloat) {
        switch phase {
        case .active(let point):
            if model.tool == .draw || NSEvent.modifierFlags.contains(.option) {
                NSCursor.crosshair.set()
            } else if let (_, kind) = hitTest(point, tileX: tileX) {
                (kind == .move ? NSCursor.openHand : NSCursor.resizeLeftRight).set()
            } else {
                NSCursor.arrow.set()
            }
        case .ended:
            NSCursor.arrow.set()
        }
    }

    // MARK: - Drawing

    /// Draws the image columns covering this tile. Column c spans [(c − ½)·hop, (c + ½)·hop]. A transposed
    /// song draws the image `semitones` rows higher, so the energy sits under the transposed notes (the rows
    /// moved past the edge are clipped; the uncovered ones stay dark).
    private func drawHeatmap(_ image: CGImage, hop: Double, smooth: Bool, semitones: Int, context: GraphicsContext, size: CGSize, range: ClosedRange<Double>, tileX: CGFloat) {
        let first = max(0, Int(floor(range.lowerBound / hop - 0.5)) - 1)
        let last = min(image.width - 1, Int(ceil(range.upperBound / hop + 0.5)) + 1)
        guard last >= first,
              let slice = image.cropping(to: CGRect(x: first, y: 0, width: last - first + 1, height: image.height))
        else { return }
        let x0 = geometry.x((Double(first) - 0.5) * hop) - tileX
        let x1 = geometry.x((Double(last) + 0.5) * hop) - tileX
        let rect = CGRect(x: x0, y: -CGFloat(semitones) * geometry.rowHeight, width: x1 - x0, height: size.height)
        var context = context
        context.clip(to: Path(CGRect(origin: .zero, size: size)))
        context.draw(Image(decorative: slice, scale: 1).interpolation(smooth ? .medium : .none), in: rect)
    }

    private func drawPitchLines(context: GraphicsContext, size: CGSize, chroma: Bool) {
        if chroma {
            for pc in 0...12 {
                let y = size.height - CGFloat(pc) * size.height / 12
                context.fill(Path(CGRect(x: 0, y: y - 0.25, width: size.width, height: 0.5)), with: .color(pc % 12 == 0 ? Theme.octaveLine : Theme.semitoneLine))
            }
            return
        }
        for midi in geometry.lowMidi...(geometry.highMidi + 1) {
            let y = geometry.y(midi: Double(midi) - 0.5)
            let isOctave = midi % 12 == 4 // boundary below each E (the range spans E1…E4)
            context.fill(
                Path(CGRect(x: 0, y: y - 0.25, width: size.width, height: 0.5)),
                with: .color(isOctave ? Theme.octaveLine : Theme.semitoneLine)
            )
        }
    }

    private func drawGrid(context: GraphicsContext, size: CGSize, range: ClosedRange<Double>, tileX: CGFloat, grid: TempoGrid) {
        let beatWidth = grid.secondsPerBeat * geometry.pixelsPerSecond
        for line in grid.lines(in: range) {
            let x = geometry.x(line.time) - tileX
            switch line.kind {
            case .bar:
                context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(Theme.barLine))
            case .beat where beatWidth > 12:
                context.fill(Path(CGRect(x: x - 0.25, y: 0, width: 0.5, height: size.height)), with: .color(Theme.beatLine))
            default:
                break
            }
        }
    }

    private func drawNotes(context: GraphicsContext, size: CGSize, notes: [Note], tileX: CGFloat, selectedID: Note.ID?, chroma: Bool) {
        let row = chroma ? size.height / 12 : geometry.rowHeight
        let height = max(row * (chroma ? 0.5 : 0.8), 3)
        for note in notes {
            let centreY = chroma
                ? size.height - (CGFloat(((note.midi % 12) + 12) % 12) + 0.5) * row
                : geometry.y(midi: Double(note.midi))
            let rect = CGRect(
                x: geometry.x(note.start) - tileX,
                y: centreY - height / 2,
                width: max(geometry.x(note.end) - geometry.x(note.start), 2),
                height: height
            )
            let path = Path(roundedRect: rect, cornerRadius: min(3, height / 3))
            let isSelected = note.id == selectedID
            context.fill(path, with: .color(isSelected ? Theme.selectedNote.opacity(0.45) : Theme.noteFill))
            context.stroke(path, with: .color(isSelected ? Theme.selectedNote : Theme.noteStroke), lineWidth: isSelected ? 2 : 1)
            if isSelected, rect.width > 40, height >= 10 {
                context.draw(
                    Text(Pitch.name(midi: note.midi)).font(.system(size: min(10, height * 0.8), weight: .bold)).foregroundStyle(.white),
                    at: CGPoint(x: rect.minX + 4, y: rect.midY),
                    anchor: .leading
                )
            }
        }
    }
}
