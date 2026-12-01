import BassCore
import SwiftUI

/// App menu › Settings… (⌘,).
struct SettingsView: View {
    enum Tab: String {
        case downloads
        case updates
    }

    @State private var tab: Tab

    init(initialTab: Tab = .downloads) {
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $tab) {
            DownloadSettingsView()
                .frame(width: 560, height: 660)
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
                .tag(Tab.downloads)
            UpdateSettingsView()
                .frame(width: 560, height: 330)
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                .tag(Tab.updates)
        }
    }
}

private struct UpdateSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var updater = model.updater
        Form {
            Section {
                LabeledContent("Installed version") {
                    if let version = updater.currentVersion {
                        Text(updater.currentBuild.map { "\(version) (build \($0))" } ?? version.description)
                            .textSelection(.enabled)
                    } else {
                        Text("Development build").foregroundStyle(.secondary)
                    }
                }
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                    .disabled(!updater.isAvailable)
                LabeledContent("Last checked") {
                    Text(updater.lastCheck?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                }
                HStack {
                    Button("Check Now") {
                        openWindow(id: "main")
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.isAvailable || updater.isBusy)
                    Spacer()
                    status
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("New versions come from the project’s GitHub releases. They’re downloaded, checked against the release’s SHA-256 and installed in place; the app then reopens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var status: some View {
        switch model.updater.state {
        case .checking:
            ProgressView().controlSize(.small)
        case .upToDate:
            Label("Up to date", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        case .available(let update), .downloading(let update, _), .installing(let update), .manualInstall(let update, _):
            Button("Version \(update.version.description) available…") {
                openWindow(id: "main")
                model.updater.showSheet = true
            }
            .buttonStyle(.link)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        case .idle:
            EmptyView()
        }
    }
}

private struct DownloadSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder") {
                    Text(model.downloadFolderDisplayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Choose…") { model.chooseDownloadFolder() }
                    Button("Show in Finder") { model.revealDownloadFolder() }
                    if !model.isDefaultDownloadFolder {
                        Button("Use Default") { model.resetDownloadFolder() }
                    }
                }
            } header: {
                Text("Download Folder")
            } footer: {
                Text("Audio from YouTube links is saved here as .m4a files and then opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("yt-dlp") {
                if let ytDlp = model.tools.ytDlp {
                    LabeledContent("Location") {
                        Text(Self.displayPath(ytDlp))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    LabeledContent("Version") {
                        Text(model.tools.ytDlpVersion ?? "Checking…")
                            .foregroundStyle(model.tools.ytDlpVersion == nil ? .secondary : .primary)
                    }
                    HStack {
                        if model.tools.ytDlpIsManaged {
                            Button(model.isUpdatingYtDlp ? "Updating…" : "Update yt-dlp") { model.updateYtDlp() }
                                .disabled(model.isUpdatingYtDlp)
                        }
                        Button("Choose Custom Location…") { model.chooseYtDlpExecutable() }
                        if model.ytDlpOverride != nil {
                            Button("Detect Automatically") { model.ytDlpOverride = nil }
                        }
                    }
                    if !model.tools.ytDlpIsManaged {
                        Text("YouTube changes often and old versions stop working: keep yt-dlp current with your package manager (brew upgrade yt-dlp).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let message = model.toolMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } else {
                    YtDlpMissingView()
                    HStack {
                        Button("Choose Custom Location…") { model.chooseYtDlpExecutable() }
                        if model.ytDlpOverride != nil {
                            Button("Detect Automatically") { model.ytDlpOverride = nil }
                        }
                    }
                }
            }

            Section {
                ToolRow(
                    name: "ffmpeg",
                    url: model.tools.ffmpeg,
                    purpose: "Converts downloads to M4A. Without it only videos with an M4A audio track can be opened."
                )
                ToolRow(
                    name: "deno",
                    url: model.tools.deno,
                    purpose: "Lets yt-dlp solve YouTube’s JavaScript challenges. Without it some videos fail."
                )
            } header: {
                Text("Helpers")
            } footer: {
                if model.tools.ffmpeg == nil || model.tools.deno == nil {
                    Text("Install with Homebrew: brew install ffmpeg deno")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshTools(checkVersion: true) }
    }

    static func displayPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

private struct ToolRow: View {
    let name: String
    let url: URL?
    let purpose: String

    var body: some View {
        LabeledContent {
            if let url {
                Label((url.path as NSString).abbreviatingWithTildeInPath, systemImage: "checkmark.circle.fill")
                    .labelStyle(StatusLabelStyle(color: .green))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Label("Not found", systemImage: "xmark.circle.fill")
                    .labelStyle(StatusLabelStyle(color: .orange))
            }
        } label: {
            Text(name)
            Text(purpose)
        }
    }
}

/// Icon tinted, text in the normal colour.
private struct StatusLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.foregroundStyle(color)
        }
    }
}
