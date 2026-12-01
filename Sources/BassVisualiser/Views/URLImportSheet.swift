import BassCore
import SwiftUI

/// Sheet for pasting a YouTube link (or any site yt-dlp supports): downloads the audio into the
/// download folder from Settings, then opens and analyses it.
struct URLImportSheet: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Open YouTube URL")
                    .font(.headline)
                Text("The audio is downloaded with yt-dlp, saved as a file and analysed like any other song. Links from other sites yt-dlp supports work too.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TextField("URL", text: $model.urlImportText, prompt: Text(verbatim: "https://www.youtube.com/watch?v=…"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .focused($fieldFocused)
                .disabled(model.isDownloading)
                .onSubmit(start)

            HStack(spacing: 4) {
                Image(systemName: "folder")
                Text("Saving to \(model.downloadFolderDisplayPath)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                SettingsLink {
                    Text("Change…")
                }
                .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if model.tools.ytDlp == nil {
                YtDlpMissingView()
            } else if model.tools.ffmpeg == nil || model.tools.deno == nil {
                Label(missingHelpersText, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            status

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Download") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear { fieldFocused = true }
    }

    @ViewBuilder
    private var status: some View {
        switch model.downloadState {
        case .idle:
            EmptyView()
        case .running(let progress):
            VStack(alignment: .leading, spacing: 4) {
                if let title = progress.title {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                ProgressView(value: progress.fraction)
                Text(progress.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var missingHelpersText: String {
        let missing = [model.tools.ffmpeg == nil ? "ffmpeg" : nil, model.tools.deno == nil ? "deno" : nil].compactMap { $0 }
        return "\(missing.joined(separator: " and ")) not found: some videos may fail. Install with: brew install \(missing.joined(separator: " "))"
    }

    private var canStart: Bool {
        !model.isDownloading && model.tools.ytDlp != nil && MediaDownloader.normalizedURL(model.urlImportText) != nil
    }

    private func start() {
        guard canStart else { return }
        model.downloadAndOpen(model.urlImportText)
    }

    private func close() {
        if model.isDownloading { model.cancelDownload() }
        model.showURLImport = false
    }
}

/// Shown when no yt-dlp was found: one-click install of the standalone build, or the Homebrew hint.
struct YtDlpMissingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                model.ytDlpOverride == nil ? "yt-dlp isn’t installed" : "No yt-dlp at your custom location",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)
            .font(.callout.weight(.medium))
            if let progress = model.ytDlpInstallProgress {
                ProgressView(value: progress)
                Text("Downloading yt-dlp… \(Int(progress * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Button("Download yt-dlp (37 MB)") { model.installYtDlp() }
                Text("Installs the official standalone build from GitHub, for Bass visualiser only. Or install it with Homebrew: brew install yt-dlp ffmpeg deno")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.toolMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
