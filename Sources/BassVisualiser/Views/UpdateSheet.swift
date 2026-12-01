import AppKit
import BassCore
import SwiftUI

/// "A new version is available" / progress / up to date / error, for the update controller's state.
struct UpdateSheet: View {
    @Environment(AppModel.self) private var model

    private var updater: UpdateController { model.updater }
    private var current: String { updater.currentVersion?.description ?? "?" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline)
                        .font(.headline)
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            detail
            buttons
        }
        .padding(20)
        .frame(width: 540)
    }

    private var headline: String {
        switch updater.state {
        case .idle, .checking: "Checking for updates…"
        case .upToDate: "You’re up to date!"
        case .available: "A new version of Bass visualiser is available!"
        case .downloading(let update, _): "Downloading Bass visualiser \(update.version)…"
        case .installing(let update): "Installing Bass visualiser \(update.version)…"
        case .manualInstall: "Finish installing the update"
        case .failed: "Update failed"
        }
    }

    private var message: String {
        switch updater.state {
        case .idle, .checking:
            "Looking for a newer version on GitHub."
        case .upToDate:
            "Bass visualiser \(current) is the newest version available."
        case .available(let update):
            "Bass visualiser \(update.version) is available. You have \(current). Would you like to install it now?"
        case .downloading(let update, _):
            "The update (\(ByteCountFormatter.string(fromByteCount: update.size, countStyle: .file))) is downloaded and verified before it’s installed."
        case .installing:
            "Bass visualiser will quit, update itself and reopen. Your edits are saved."
        case .manualInstall(_, let problem):
            problem + " The new version was opened in Finder: drag Bass visualiser to your Applications folder to finish."
        case .failed(let message):
            message
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch updater.state {
        case .checking, .installing:
            ProgressView()
                .progressViewStyle(.linear)
        case .downloading(_, let fraction):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        case .available(let update) where !update.notes.isEmpty:
            VStack(alignment: .leading, spacing: 6) {
                // Notes that bring their own heading don't need ours.
                if !update.notes.hasPrefix("#") {
                    Text("What’s new")
                        .font(.subheadline.weight(.semibold))
                }
                ScrollView {
                    Text(Self.renderNotes(update.notes))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            switch updater.state {
            case .available:
                Button("Skip This Version") { updater.skipThisVersion() }
                Spacer()
                Button("Remind Me Later") { updater.remindLater() }
                    .keyboardShortcut(.cancelAction)
                Button("Install and Relaunch") { updater.install() }
                    .keyboardShortcut(.defaultAction)
            case .downloading:
                Spacer()
                Button("Cancel") { updater.cancelDownload() }
                    .keyboardShortcut(.cancelAction)
            case .installing:
                EmptyView()
            case .checking:
                Spacer()
                Button("Cancel") { updater.dismiss() }
                    .keyboardShortcut(.cancelAction)
            case .manualInstall:
                Button("Show Release Page") { updater.openReleasePage() }
                Spacer()
                Button("OK") { updater.dismiss() }
                    .keyboardShortcut(.defaultAction)
            case .failed:
                Button("Show Release Page") { updater.openReleasePage() }
                Spacer()
                Button("Close") { updater.dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Try Again") { updater.checkForUpdates() }
                    .keyboardShortcut(.defaultAction)
            case .idle, .upToDate:
                Spacer()
                Button("OK") { updater.dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Inline markdown with line breaks kept; `#` headings become bold lines.
    static func renderNotes(_ notes: String) -> AttributedString {
        let text = notes.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { return String(line) }
            let title = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? "" : "**\(title)**"
        }.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(notes)
    }
}
