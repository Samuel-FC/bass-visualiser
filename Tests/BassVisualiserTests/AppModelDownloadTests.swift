import Foundation
import Testing
@testable import BassCore
@testable import BassVisualiser

@MainActor
@Suite("App model downloads", .serialized)
struct AppModelDownloadTests {
    struct Fixture {
        var model: AppModel
        var defaults: UserDefaults
        var suiteName: String
        var directory: URL
        var tools: ToolLocator
        var store: TranscriptStore
    }

    /// A model with its own UserDefaults suite and a tool locator that only sees `directory/tools`.
    func withModel(_ body: @MainActor (Fixture) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-dlapp-\(UUID().uuidString)", isDirectory: true)
        let toolsDir = dir.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: toolsDir, withIntermediateDirectories: true)
        let suiteName = "bassvis-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }
        let locator = ToolLocator(searchDirectories: [], managedDirectory: dir.appendingPathComponent("managed", isDirectory: true))
        let store = TranscriptStore(directory: dir.appendingPathComponent("store"))
        let model = AppModel(transcriptStore: store, defaults: defaults, toolLocator: locator)
        try await body(Fixture(model: model, defaults: defaults, suiteName: suiteName, directory: dir, tools: locator, store: store))
    }

    /// Writes a fake yt-dlp into `directory/tools` that "downloads" a synthetic bass line.
    func installFakeYtDlp(in fixture: Fixture) throws -> URL {
        let source = try AppModelEditingTests.makeAudio(in: fixture.directory)
        let toolsDir = fixture.directory.appendingPathComponent("tools", isDirectory: true)
        let script = """
        #!/bin/sh
        folder=""
        while [ $# -gt 0 ]; do
          case "$1" in
            -P) folder="$2"; shift 2 ;;
            *) shift ;;
          esac
        done
        echo "bv-title abc123 Fake Bass Line"
        echo "bv-progress 500 1000 NA"
        echo "bv-progress 1000 1000 NA"
        cp "\(source.path)" "$folder/Fake Bass Line [abc123].wav"
        echo "bv-file $folder/Fake Bass Line [abc123].wav"
        """
        let url = toolsDir.appendingPathComponent("yt-dlp")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<750 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func defaultFolderAndPersistence() async throws {
        try await withModel { f in
            #expect(f.model.downloadFolder.path.hasSuffix("Music/Bass visualiser"))
            #expect(f.model.isDefaultDownloadFolder)

            let custom = f.directory.appendingPathComponent("Songs", isDirectory: true)
            f.model.downloadFolder = custom
            f.model.ytDlpOverride = URL(fileURLWithPath: "/somewhere/yt-dlp")
            let reopened = AppModel(transcriptStore: f.store, defaults: f.defaults, toolLocator: f.tools)
            #expect(reopened.downloadFolder.path == custom.path)
            #expect(reopened.ytDlpOverride?.path == "/somewhere/yt-dlp")
            #expect(!reopened.isDefaultDownloadFolder)

            reopened.resetDownloadFolder()
            reopened.ytDlpOverride = nil
            #expect(f.defaults.string(forKey: DownloadPreferences.folderKey) == nil)
            #expect(f.defaults.string(forKey: DownloadPreferences.ytDlpKey) == nil)
        }
    }

    @Test func downloadsThenOpensAndAnalyses() async throws {
        try await withModel { f in
            let folder = f.directory.appendingPathComponent("Downloads", isDirectory: true)
            f.model.downloadFolder = folder
            f.model.ytDlpOverride = try installFakeYtDlp(in: f)
            #expect(f.model.tools.ytDlp == f.model.ytDlpOverride)

            f.model.presentURLImport("https://www.youtube.com/watch?v=abc123")
            #expect(f.model.showURLImport)
            f.model.downloadAndOpen(f.model.urlImportText)
            #expect(f.model.isDownloading)

            try await waitUntil { f.model.analysisState == .done }
            #expect(f.model.downloadState == .idle)
            #expect(!f.model.showURLImport)
            #expect(f.model.audioURL?.lastPathComponent == "Fake Bass Line [abc123].wav")
            #expect(f.model.audioURL?.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path)
            #expect(f.model.notes.map(\.midi) == [28, 31, 33, 35, 36, 38, 40, 43])
        }
    }

    @Test func missingYtDlpFailsWithAHint() async throws {
        try await withModel { f in
            f.model.ytDlpOverride = f.directory.appendingPathComponent("nowhere/yt-dlp")
            #expect(f.model.tools.ytDlp == nil)
            f.model.downloadAndOpen("https://youtu.be/abc123")
            guard case .failed(let message) = f.model.downloadState else {
                Issue.record("expected a failure, got \(f.model.downloadState)")
                return
            }
            #expect(message.contains("yt-dlp"))
            #expect(f.model.audioURL == nil)

            f.model.downloadAndOpen("not a link")
            #expect(f.model.downloadState == .failed(MediaDownloadError.invalidURL.localizedDescription))
        }
    }

    @Test func droppingAWebLinkStartsADownload() async throws {
        try await withModel { f in
            f.model.downloadFolder = f.directory.appendingPathComponent("Downloads", isDirectory: true)
            f.model.ytDlpOverride = try installFakeYtDlp(in: f)
            #expect(f.model.handleDrop([try #require(URL(string: "https://youtu.be/abc123"))]))
            #expect(f.model.showURLImport)
            #expect(f.model.urlImportText == "https://youtu.be/abc123")
            #expect(f.model.isDownloading)
            f.model.cancelDownload()
            #expect(f.model.downloadState == .idle)
            // Web links that aren't http(s), and unsupported local files, are ignored.
            #expect(!f.model.handleDrop([URL(fileURLWithPath: "/tmp/notes.txt")]))
        }
    }
}
