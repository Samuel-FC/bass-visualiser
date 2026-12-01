import BassCore
import SwiftUI

struct TransportBar: View {
    @Environment(AppModel.self) private var model
    @State private var scrubTime: Double?

    var body: some View {
        let playback = model.playback
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Button { playback.seek(to: 0) } label: {
                    Image(systemName: "backward.end.fill")
                }
                .help("Go to start")
                Button { playback.togglePlayPause() } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18)
                }
                .help("Play / Pause (Space)")
            }
            .buttonStyle(.borderless)
            .font(.title3)

            VStack(alignment: .leading, spacing: 0) {
                Text(TimeFormat.clockPrecise(scrubTime ?? playback.currentTime))
                    .font(.system(.body, design: .monospaced))
                Text("Bar \(model.grid.positionLabel(at: scrubTime ?? playback.currentTime))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 92, alignment: .leading)

            Slider(
                value: Binding(
                    get: { scrubTime ?? playback.currentTime },
                    set: { scrubTime = $0; playback.seek(to: $0) }
                ),
                in: 0...max(playback.duration, 0.01),
                onEditingChanged: { editing in if !editing { scrubTime = nil } }
            )
            .controlSize(.small)

            Text(TimeFormat.clock(playback.duration))
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            Divider().frame(height: 22)

            HStack(spacing: 6) {
                Image(systemName: "tortoise")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(get: { Double(playback.rate) }, set: { playback.rate = Float($0) }),
                    in: Double(PlaybackController.rateRange.lowerBound)...Double(PlaybackController.rateRange.upperBound),
                    step: 0.05
                )
                .frame(minWidth: 60, idealWidth: 110, maxWidth: 110)
                .controlSize(.small)
                .help("Playback speed (pitch is preserved)")
                Text("\(Int((playback.rate * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 38, alignment: .trailing)
                    .onTapGesture(count: 2) { playback.rate = 1 }
                    .help("Double-click to reset to 100%")
            }

            TransposeControl()

            if model.stems != nil {
                Picker("Play", selection: Bindable(model).playbackSource) {
                    ForEach(AppModel.PlaybackSource.allCases) { source in
                        Text(source.rawValue).tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                .controlSize(.small)
                .help("Listen to the full mix, the separated bass alone, or the song without bass (play along)")
            }

            Toggle(isOn: Binding(get: { playback.bassSolo }, set: { playback.bassSolo = $0 })) {
                Label("Bass solo", systemImage: "speaker.wave.2")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Low-pass the monitored audio so the bass stands out (⇧⌘B)")

            Divider().frame(height: 22)

            HStack(spacing: 2) {
                Button { model.zoom(by: 1 / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom out (⌘-)")
                Button { model.zoom(by: 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom in (⌘+)")
            }
            .buttonStyle(.borderless)
        }
        .disabled(!model.hasAudio)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// − / + buttons that transpose the whole song a semitone at a time (audio, notes, chords and tab).
private struct TransposeControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            Text("Key")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.trailing, 2)
            Button { model.transposeSong(by: -1) } label: {
                Image(systemName: "minus")
                    .frame(width: 16, height: 16)
            }
            .disabled(!model.canTransposeDown)
            .help("Transpose the song down a semitone (⌥⌘↓)")
            Text(Transposition.label(model.transposition))
                .font(.callout.monospacedDigit().weight(model.transposition == 0 ? .regular : .semibold))
                .foregroundStyle(model.transposition == 0 ? Color.secondary : Color.accentColor)
                .frame(width: 28)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.setTransposition(0) }
                .help(model.transposition == 0
                    ? "Original key. Use − and + to transpose the audio, notes, chords and tab."
                    : "\(Transposition.description(model.transposition) ?? ""). Double-click to go back to the original key (⌥⌘0).")
            Button { model.transposeSong(by: 1) } label: {
                Image(systemName: "plus")
                    .frame(width: 16, height: 16)
            }
            .disabled(!model.canTransposeUp)
            .help("Transpose the song up a semitone (⌥⌘↑)")
        }
        .buttonStyle(.borderless)
        .fixedSize()
    }
}

enum TimeFormat {
    /// "m:ss"
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "m:ss.cc"
    static func clockPrecise(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let minutes = Int(clamped / 60)
        let rest = clamped - Double(minutes * 60)
        return String(format: "%d:%05.2f", minutes, rest)
    }
}
