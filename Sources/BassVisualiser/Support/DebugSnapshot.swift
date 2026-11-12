import AppKit

/// Developer aid: launch with `--snapshot=<out.png>` to render the main window into a PNG and quit.
/// Optional: `--open=<audio file>` loads a file first, `--play-at=<seconds>` seeks the playhead, `--play` starts playback,
/// `--snapshot-delay=<seconds>` waits longer (e.g. for analysis), `--window-size=<w>x<h>` resizes,
/// `--select-note=<index>`, `--select-at=<seconds>`, `--tool=draw`, `--zoom=<px per s>`,
/// `--heatmap=notes|chroma`, `--source=bass` set up the view.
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
            model.open(url: URL(fileURLWithPath: path))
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

    private static func capture(to url: URL) {
        guard let window = mainWindow,
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            let list = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
            FileHandle.standardError.write(Data("snapshot: no window among \(list)\n".utf8))
            return
        }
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
