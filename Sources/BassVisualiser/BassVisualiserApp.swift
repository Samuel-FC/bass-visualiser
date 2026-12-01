import AppKit
import SwiftUI

@main
struct BassVisualiserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    init() {
        // `--analyze=<file>` runs without UI and exits (see HeadlessCLI).
        HeadlessCLI.runIfRequested()
    }

    var body: some Scene {
        Window("Bass visualiser", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            AppCommands(model: model)
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

extension AppModel {
    /// The single app-wide model (also reachable from the AppKit delegate for Finder "Open With").
    static let shared = AppModel()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        MainActor.assumeIsolated {
            DebugSnapshot.runIfRequested(model: AppModel.shared)
            AppModel.shared.updater.checkOnLaunchIfDue()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            _ = AppModel.shared.handleDrop(urls)
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { model.updater.checkForUpdates() }
                .disabled(!model.updater.isAvailable)
        }
        CommandGroup(replacing: .newItem) {
            Button("Open Audio File…") { model.presentOpenPanel() }
                .keyboardShortcut("o")
            Button("Open YouTube URL…") { model.presentURLImport() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(after: .importExport) {
            Button("Export Tab PDF…") { model.exportTabPDF() }
                .keyboardShortcut("e")
                .disabled(!model.canExport)
            Divider()
            Button("Clear Cached Stems (\(ByteCountFormatter.string(fromByteCount: model.stemCacheSize, countStyle: .file)))") {
                model.clearStemCache()
            }
        }
        CommandGroup(replacing: .undoRedo) {
            Button(model.undoTitle) { model.undo() }
                .keyboardShortcut("z")
                .disabled(!model.canUndo)
            Button(model.redoTitle) { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Tab as Text") { model.copyTabAsText() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!model.canExport)
            Button("Delete Note") { model.deleteSelectedNote() }
                .disabled(model.selectedNoteID == nil)
            Divider()
            Button("Revert to Detected Notes") { model.revertToDetected() }
                .disabled(model.analysis == nil || !model.isTranscriptEdited)
        }
        CommandMenu("Playback") {
            Button(model.playback.isPlaying ? "Pause" : "Play") { model.playback.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.hasAudio)
            Button("Back 5 Seconds") { model.playback.skip(by: -5) }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(!model.hasAudio)
            Button("Forward 5 Seconds") { model.playback.skip(by: 5) }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(!model.hasAudio)
            Button("Go to Start") { model.playback.seek(to: 0) }
                .keyboardShortcut(.home, modifiers: [])
                .disabled(!model.hasAudio)
            Divider()
            Toggle("Bass Solo (Low-pass Monitor)", isOn: Binding(
                get: { model.playback.bassSolo },
                set: { model.playback.bassSolo = $0 }
            ))
            .keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Button("Transpose Up a Semitone") { model.transposeSong(by: 1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(!model.canTransposeUp)
            Button("Transpose Down a Semitone") { model.transposeSong(by: -1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(!model.canTransposeDown)
            Button("Original Key") { model.setTransposition(0) }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(model.transposition == 0)
        }
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { model.zoom(by: 1.5) }
                .keyboardShortcut("+")
            Button("Zoom Out") { model.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
            Divider()
        }
    }
}
