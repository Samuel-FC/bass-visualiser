import BassCore
import SwiftUI

/// Bar above the transport showing the selected note: pitch, fretboard position, timing, lock.
struct NoteInspectorBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let note = model.selectedNote {
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    Button { model.transposeSelected(by: -1) } label: { Image(systemName: "chevron.down") }
                        .help("Down a semitone (⌥↓)")
                    Text(Pitch.name(midi: note.midi))
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .frame(minWidth: 44)
                    Button { model.transposeSelected(by: 1) } label: { Image(systemName: "chevron.up") }
                        .help("Up a semitone (⌥↑)")
                    if note.octaveShift != 0 {
                        Text(note.octaveShift > 0 ? "8va" : "8vb")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .help(note.octaveShift > 0
                                ? "Written an octave higher: transposed, this note would be below the low E string."
                                : "Written an octave lower: transposed, this note would be above the bass range.")
                    }
                }
                .buttonStyle(.borderless)

                Divider().frame(height: 20)

                // Every playable position; the current one is highlighted.
                HStack(spacing: 4) {
                    ForEach(model.tuning.positions(for: note.midi), id: \.self) { position in
                        let isCurrent = position == note.position
                        Button {
                            model.setPosition(position, for: note.id)
                        } label: {
                            Text("\(model.tuning.stringNames[position.string]) \(position.fret)")
                                .font(.callout.monospacedDigit().weight(isCurrent ? .bold : .regular))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(isCurrent ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.1))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Play on the \(model.tuning.stringNames[position.string]) string, fret \(position.fret)")
                    }
                    if model.tuning.positions(for: note.midi).isEmpty {
                        Text("Not playable in this tuning").foregroundStyle(.secondary).font(.callout)
                    }
                }

                Toggle(isOn: Binding(get: { note.isPositionLocked }, set: { _ in model.toggleLockSelected() })) {
                    Image(systemName: note.isPositionLocked ? "lock.fill" : "lock.open")
                }
                .toggleStyle(.button)
                .help("Lock this fingering so automatic fret selection keeps it")

                Divider().frame(height: 20)

                Text("\(TimeFormat.clockPrecise(note.start)) · \(Int((note.duration * 1000).rounded())) ms · bar \(model.grid.positionLabel(at: note.start))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Button { model.auditionSelected() } label: { Label("Play Note", systemImage: "speaker.wave.2") }
                    .help("Play just this note (Return)")
                Button(role: .destructive) { model.deleteSelectedNote() } label: { Label("Delete", systemImage: "trash") }
                    .help("Delete note (⌫)")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }
}
