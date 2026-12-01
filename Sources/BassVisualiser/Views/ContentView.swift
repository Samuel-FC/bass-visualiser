import BassCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if model.hasAudio {
                    TimelinePanel()
                        .overlay(alignment: .topTrailing) { AnalysisBadge().padding(.top, Theme.rulerHeight + 10).padding(.trailing, 14) }
                } else {
                    EmptyStateView()
                }
                Divider()
                NoteInspectorBar()
                TransportBar()
            }
            // On the detail stack (not the split view) so it doesn't share a view with the URL sheet.
            .sheet(isPresented: Bindable(model.updater).showSheet) {
                UpdateSheet()
                    .environment(model)
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
        }
        .navigationTitle(model.title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbarContent }
        .dropDestination(for: URL.self) { urls, _ in
            model.handleDrop(urls)
        } isTargeted: { isDropTargeted = $0 }
        .sheet(isPresented: $model.showURLImport) {
            URLImportSheet()
                .environment(model)
        }

        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            ),
            presenting: model.errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    /// "Standard (E A D G)", plus "· Transposed +2 semitones" when the song is transposed.
    private var subtitle: String {
        guard model.hasAudio else { return "" }
        return [model.tuning.name, Transposition.description(model.transposition)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                model.presentOpenPanel()
            } label: {
                Label("Open", systemImage: "folder")
            }
            .help("Open an audio file (⌘O)")

            Button {
                model.presentURLImport()
            } label: {
                Label("Open YouTube URL", systemImage: "link")
            }
            .help("Download and open the audio of a YouTube video (⇧⌘O)")
        }
        ToolbarItem(placement: .principal) {
            Picker("Tool", selection: Bindable(model).tool) {
                ForEach(AppModel.EditTool.allCases) { tool in
                    Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .disabled(!model.hasAudio)
            .help("Select (V): click, move and resize notes · Draw (D): drag on the heatmap to add notes (or ⌥-drag)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.playback.togglePlayPause()
            } label: {
                Label(
                    model.playback.isPlaying ? "Pause" : "Play",
                    systemImage: model.playback.isPlaying ? "pause.fill" : "play.fill"
                )
            }
            .disabled(!model.hasAudio)
            .help("Play / Pause (Space)")

            Button {
                model.exportTabPDF()
            } label: {
                Label("Export Tab PDF", systemImage: "doc.richtext")
            }
            .disabled(!model.canExport)
            .help("Export the tablature as a PDF (⌘E)")
        }
    }
}

/// Floating progress indicator shown while the analysis runs.
private struct AnalysisBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .running(let fraction, let stage) = model.analysisState {
            HStack(spacing: 10) {
                ProgressView(value: fraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Analysing bassline…").font(.callout.weight(.medium))
                    Text("\(stage) · \(Int(fraction * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .transition(.opacity)
        }
    }
}

private struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("No Audio Loaded", systemImage: "waveform")
        } description: {
            Text("Drop an .mp3, .wav, .m4a or .flac file or a YouTube link here, or open one to start extracting the bassline.")
        } actions: {
            Button("Open Audio File…") { model.presentOpenPanel() }
                .keyboardShortcut("o")
                .buttonStyle(.borderedProminent)
            Button("Open YouTube URL…") { model.presentURLImport() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
