import AppKit
import BassCore
import SwiftUI

/// Developer aid: launch with `--snapshot=<out.png>` to render the main window into a PNG and quit.
/// Optional: `--open=<audio file or http(s) link>` loads a file first (a link is downloaded with yt-dlp),
/// `--play-at=<seconds>` seeks the playhead, `--play` starts playback,
/// `--snapshot-delay=<seconds>` waits longer (e.g. for analysis), `--window-size=<w>x<h>` resizes,
/// `--select-note=<index>`, `--select-at=<seconds>`, `--tool=draw`, `--zoom=<px per s>`,
/// `--heatmap=notes|chroma`, `--source=bass` set up the view.
/// `--snapshot-panel=settings|url` renders the Settings pane or the YouTube URL sheet in a window of its own
/// instead; `--url-text=<text>`, `--download-state=running|failed` and `--simulate-missing-tools` set up the sheet.
///
/// Flags are single `--key=value` tokens on purpose: AppKit pairs up `-key value` arguments and treats a
/// leftover bare path as a file to open at launch, which suppresses the main window.
/// Uses the window's own view hierarchy (`cacheDisplay`), so no Screen Recording permission is needed.
@MainActor
enum DebugSnapshot {
    static func value(after flag: String) -> String? {
        let prefix = flag + "="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    static func runIfRequested(model: AppModel) {
        if let path = value(after: "--open") {
            if MediaDownloader.isWebURL(path) {
                model.downloadAndOpen(path)
            } else {
                model.open(url: URL(fileURLWithPath: path))
            }
        }
        if let seconds = value(after: "--play-at").flatMap(Double.init) {
            model.playback.seek(to: seconds)
        }
        let shouldPlay = ProcessInfo.processInfo.arguments.contains("--play")
        let output = value(after: "--snapshot")
        guard shouldPlay || output != nil else { return }
        let delay = value(after: "--snapshot-delay").flatMap(Double.init) ?? 1.5

        Task { @MainActor in
            // The SwiftUI window may not exist yet right after launch. Starting the audio engine
            // before it exists prevents the window from appearing, so wait for it first.
            for _ in 0..<50 where mainWindow == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // Wait for a download (up to 5 minutes), then for the analysis it starts.
            for _ in 0..<3000 where model.isDownloading {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if case .failed(let message) = model.downloadState {
                FileHandle.standardError.write(Data("download failed: \(message)\n".utf8))
            }
            // Wait for a running analysis (up to 2 minutes) so the heatmap is in the snapshot.
            for _ in 0..<1200 where model.isAnalyzing {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let index = value(after: "--select-note").flatMap(Int.init) {
                let sorted = model.notes.sorted { $0.start < $1.start }
                if sorted.indices.contains(index) { model.select(sorted[index].id) }
            }
            if value(after: "--tool") == "draw" { model.tool = .draw }
            if let zoom = value(after: "--zoom").flatMap(Double.init) { model.pixelsPerSecond = zoom }
            switch value(after: "--heatmap") {
            case "notes": model.heatmapMode = .salience
            case "chroma": model.heatmapMode = .bassChroma
            default: break
            }
            if let time = value(after: "--select-at").flatMap(Double.init),
               let note = model.notes.sorted(by: { $0.start < $1.start }).first(where: { $0.start >= time }) {
                model.select(note.id)
            }
            if value(after: "--source") == "bass" { model.playbackSource = .bass }
            if shouldPlay {
                model.playback.play()
            }
            guard let output else { return }
            if let panel = value(after: "--snapshot-panel") {
                await capturePanel(panel, model: model, delay: delay, to: URL(fileURLWithPath: output))
                NSApp.terminate(nil)
                return
            }
            if let size = value(after: "--window-size")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2,
               let window = mainWindow {
                window.setContentSize(NSSize(width: size[0], height: size[1]))
            }
            try? await Task.sleep(for: .seconds(delay))
            capture(to: URL(fileURLWithPath: output))
            NSApp.terminate(nil)
        }
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.contentView != nil && $0.frame.width > 300 && !($0 is NSPanel) }
    }

    /// Renders the Settings pane or the URL sheet in a plain window of its own (sheets and the
    /// Settings scene can't be captured from the main window).
    private static func capturePanel(_ name: String, model: AppModel, delay: Double, to url: URL) async {
        let root: AnyView
        switch name {
        case "settings":
            root = AnyView(SettingsView().environment(model))
        default:
            if let text = value(after: "--url-text") { model.urlImportText = text }
            switch value(after: "--download-state") {
            case "running":
                model.downloadState = .running(DownloadProgress(stage: .downloading, fraction: 0.42, title: "Lake Street Dive – Hypotheticals"))
            case "failed":
                model.downloadState = .failed(MediaDownloadError.failed("This video is unavailable").localizedDescription)
            default:
                break
            }
            root = AnyView(URLImportSheet().environment(model))
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)
        window.center()
        window.orderFront(nil)
        try? await Task.sleep(for: .seconds(0.3))
        // After the views appeared (Settings refreshes the tool status on appear).
        if ProcessInfo.processInfo.arguments.contains("--simulate-missing-tools") {
            model.tools = AppModel.ToolStatus()
        }
        try? await Task.sleep(for: .seconds(delay))
        window.setContentSize(hosting.fittingSize)
        capture(window: window, to: url)
    }

    private static func capture(to url: URL) {
        guard let window = mainWindow else {
            let list = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
            FileHandle.standardError.write(Data("snapshot: no window among \(list)\n".utf8))
            return
        }
        capture(window: window, to: url)
    }

    private static func capture(window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try data.write(to: url)
            print("snapshot: wrote \(url.path)")
        } catch {
            FileHandle.standardError.write(Data("snapshot: \(error)\n".utf8))
        }
    }
}
