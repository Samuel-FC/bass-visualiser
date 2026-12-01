import BassCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReanalyse = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("File") {
                if let url = model.audioURL {
                    LabeledContent("Name", value: url.lastPathComponent)
                    LabeledContent("Duration", value: TimeFormat.clock(model.playback.duration))
                } else {
                    Text("No file loaded").foregroundStyle(.secondary)
                }
                Button("Open Audio File…") { model.presentOpenPanel() }
                Button("Open YouTube URL…") { model.presentURLImport() }
            }

            Section("Analysis") {
                AnalysisStatusRow()
                if let restored = model.restoredSavedEdits {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Restored your edits from \(restored.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock.arrow.circlepath")
                            .font(.caption)
                        Button("Revert to Detected Notes") { model.revertToDetected() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                Toggle("Separate bass (AI)", isOn: $model.settings.separateBass)
                    .help("Splits the song into stems with HTDemucs and analyses the isolated bass and drums: far cleaner notes and tempo on full mixes")
                if model.settings.separateBass && !model.separationModelInstalled {
                    if let progress = model.modelDownloadProgress {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: progress)
                            Text("Downloading separation model… \(Int(progress * 100))%")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Download Separation Model (287 MB)") { model.installSeparationModel() }
                            Text("One-time download of HTDemucs (MIT licence). Until then the full mix is analysed.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("Detect chords", isOn: $model.settings.detectChords)
                    .help("Chordino-style chord detection: labels the tab and guides which bass notes are likely")
                Toggle("Fix sub-octave doubling", isOn: Binding(
                    get: { model.settings.tracker.subOctaveThreshold != nil },
                    set: { model.settings.tracker.subOctaveThreshold = $0 ? -20 : nil }
                ))
                .help("Many mixes double the bass with a sine an octave lower; this keeps notes in the octave the bass actually plays")
                LabeledContent("Low-pass") {
                    Stepper(value: $model.settings.lowPassCutoff, in: 150...800, step: 10) {
                        Text("\(Int(model.settings.lowPassCutoff)) Hz").monospacedDigit()
                    }
                }
                LabeledContent("Sensitivity") {
                    Slider(value: $model.settings.tracker.sensitivity, in: 0...1)
                        .frame(width: 120)
                }
                .help("Higher finds quieter notes")
                Picker("Highest note", selection: $model.settings.tracker.highestNote) {
                    ForEach([48, 52, 55, 60, 64], id: \.self) { midi in
                        Text(Pitch.name(midi: midi)).tag(midi)
                    }
                }
                .help("Notes above this are never transcribed, which keeps vocals and keys out of the tab. Raise it for bass solos or high fills.")
                LabeledContent("Cleanup") {
                    Slider(value: $model.settings.tracker.cleanup, in: 0...1)
                        .frame(width: 120)
                }
                .help("Removes short, weak notes such as kick-drum thumps and bleed. 0 keeps everything.")
                Toggle("Ignore kick drums", isOn: $model.settings.salience.drumAtoms)
                    .help("Models kick drums separately so they aren't mistaken for low notes")
                if model.settingsNeedReanalysis {
                    Label("Settings changed: re-analyse to apply", systemImage: "arrow.clockwise")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Button(model.isAnalyzing ? "Analysing…" : "Re-analyse") {
                    if model.isTranscriptEdited { confirmReanalyse = true } else { model.analyze() }
                }
                .disabled(!model.hasAudio || model.isAnalyzing)
                .help("Run the analysis again with the settings above")
                .confirmationDialog("Re-analyse and replace your edited notes?", isPresented: $confirmReanalyse) {
                    Button("Re-analyse", role: .destructive) { model.analyze() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your manual note corrections for this file will be replaced by a fresh detection. You can undo this afterwards.")
                }
            }

            Section("Tab") {
                Picker("Fingering", selection: Binding(get: { model.fingeringStyle }, set: { model.fingeringStyle = $0 })) {
                    ForEach(FingeringStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .help("Where notes go on the neck. Notes you placed yourself (blue) are kept.")
            }

            Section("Display") {
                Picker("Heatmap", selection: $model.heatmapMode) {
                    ForEach(AppModel.HeatmapMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .help("Spectrum: raw log-frequency energy (3 bins per semitone). Notes: harmonic-aware note salience.")
                LabeledContent("Gain") {
                    Slider(value: $model.heatmapGain, in: -24...24)
                        .frame(width: 120)
                }
                LabeledContent("Contrast") {
                    // Higher contrast = smaller visible dynamic range.
                    Slider(
                        value: Binding(get: { 100 - model.heatmapRange }, set: { model.heatmapRange = 100 - $0 }),
                        in: 20...80
                    )
                    .frame(width: 120)
                }
                Toggle("Show detected notes", isOn: $model.showNotes)
                Toggle("Show beat grid", isOn: $model.showGrid)
                Toggle("Follow playhead", isOn: $model.followPlayhead)
            }

            Section("Tempo & Grid") {
                LabeledContent("Tempo") {
                    HStack(spacing: 4) {
                        TextField("BPM", value: $model.grid.bpm, format: .number.precision(.fractionLength(0...1)))
                            .labelsHidden()
                            .frame(width: 56)
                            .multilineTextAlignment(.trailing)
                        Text("BPM").foregroundStyle(.secondary)
                        Stepper("", value: $model.grid.bpm, in: TempoGrid.bpmRange, step: 1)
                            .labelsHidden()
                    }
                }
                HStack {
                    Button("÷2") { model.scaleTempo(by: 0.5) }
                        .help("Halve the tempo")
                    Button("×2") { model.scaleTempo(by: 2) }
                        .help("Double the tempo")
                    Button("Tap") { model.tapTempo() }
                        .keyboardShortcut("t", modifiers: [])
                        .help("Tap along to set the tempo (T)")
                    Spacer()
                    if let detected = model.detectedBPM {
                        Button("Detected \(detected, specifier: "%.1f")") { model.resetTempoToDetected() }
                            .buttonStyle(.link)
                            .help("Reset tempo and downbeat to the detected values")
                    }
                }
                .controlSize(.small)
                Picker("Time signature", selection: timeSignature) {
                    ForEach(TimeSignatureOption.all) { option in
                        Text(option.label).tag(option)
                    }
                }
                LabeledContent("Downbeat") {
                    HStack(spacing: 6) {
                        Text(String(format: "%.3f s", model.grid.downbeat)).monospacedDigit()
                        Button("Set to Playhead") { model.setDownbeatToPlayhead() }
                            .controlSize(.small)
                            .help("Bar 1 starts at the current playhead position (or drag the orange marker on the ruler)")
                    }
                }
                Toggle("Ruler shows bars", isOn: $model.rulerShowsBars)
            }

            Section("Tuning") {
                LabeledContent("Strings", value: model.tuning.stringNames.joined(separator: " "))
                LabeledContent("Range", value: "\(Pitch.name(midi: model.tuning.range.lowerBound)) – \(Pitch.name(midi: model.tuning.range.upperBound))")
            }
        }
        .formStyle(.grouped)
    }

    private var timeSignature: Binding<TimeSignatureOption> {
        Binding(
            get: { TimeSignatureOption(beats: model.grid.beatsPerBar, unit: model.grid.beatUnit) },
            set: {
                model.grid.beatsPerBar = $0.beats
                model.grid.beatUnit = $0.unit
            }
        )
    }
}

private struct AnalysisStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.analysisState {
        case .idle:
            Text("Open a file to analyse it").foregroundStyle(.secondary)
        case .running(let fraction, let stage):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                Text(stage).font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .font(.caption)
        case .done:
            LabeledContent("Notes", value: "\(model.notes.count)")
        }
    }
}

struct TimeSignatureOption: Hashable, Identifiable {
    var beats: Int
    var unit: Int
    var id: String { label }
    var label: String { "\(beats)/\(unit)" }

    static let all: [TimeSignatureOption] = [
        .init(beats: 4, unit: 4), .init(beats: 3, unit: 4), .init(beats: 2, unit: 4),
        .init(beats: 5, unit: 4), .init(beats: 6, unit: 8), .init(beats: 7, unit: 8),
        .init(beats: 12, unit: 8),
    ]
}
