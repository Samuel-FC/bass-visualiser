import Foundation
import Testing
@testable import BassCore

/// A stand-in for yt-dlp: a shell script that understands `-P <folder>` and prints the same
/// `bv-…` lines our `--print`/`--progress-template` arguments make the real tool print.
enum FakeYtDlp {
    static func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes an executable script named `yt-dlp` with `body` after the argument parsing.
    static func write(in directory: URL, body: String) throws -> URL {
        let script = """
        #!/bin/sh
        folder=""
        while [ $# -gt 0 ]; do
          case "$1" in
            -P) folder="$2"; shift 2 ;;
            *) shift ;;
          esac
        done
        \(body)
        """
        let url = directory.appendingPathComponent("yt-dlp")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Succeeds: reports title and progress, copies `source` into the folder, reports the file.
    static func succeeding(in directory: URL, copying source: URL, id: String = "abc123", title: String = "Fake Song") throws -> URL {
        let name = "\(title) [\(id)].\(source.pathExtension)"
        return try write(in: directory, body: """
        echo "bv-title \(id) \(title)"
        echo "WARNING: [youtube] a harmless warning" >&2
        echo "bv-progress 0 1000 NA"
        echo "bv-progress 250 NA 1000"
        echo "bv-progress 500 1000 NA"
        echo "bv-progress 1000 1000 NA"
        cp "\(source.path)" "$folder/\(name)"
        echo "bv-file $folder/\(name)"
        """)
    }
}

/// Thread-safe collector for callbacks.
final class Collector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [T] = []
    func append(_ value: T) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [T] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

@Suite("Media download")
struct MediaDownloadTests {
    // MARK: URLs

    @Test func normalizesYouTubeLinks() {
        let cases: [(String, String)] = [
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw", "https://www.youtube.com/watch?v=jNQXAC9IVRw"),
            ("  https://youtu.be/jNQXAC9IVRw\n", "https://youtu.be/jNQXAC9IVRw"),
            ("youtu.be/jNQXAC9IVRw", "https://youtu.be/jNQXAC9IVRw"),
            ("www.youtube.com/watch?v=jNQXAC9IVRw&list=PL123", "https://www.youtube.com/watch?v=jNQXAC9IVRw&list=PL123"),
            ("https://music.youtube.com/watch?v=abc", "https://music.youtube.com/watch?v=abc"),
            ("https://www.youtube.com/shorts/abc", "https://www.youtube.com/shorts/abc"),
            ("http://soundcloud.com/artist/track", "http://soundcloud.com/artist/track"),
        ]
        for (input, expected) in cases {
            #expect(MediaDownloader.normalizedURL(input)?.absoluteString == expected, "\(input)")
        }
    }

    @Test func rejectsNonWebText() {
        for input in ["", "   ", "hello", "file:///Users/me/song.mp3", "ftp://example.com/a", "two words.com", "localhost/x", "mailto:a@b.com"] {
            #expect(MediaDownloader.normalizedURL(input) == nil, "\(input)")
        }
        // Explicit-scheme check used where local paths are accepted too (CLI, drops).
        #expect(MediaDownloader.isWebURL("https://youtu.be/x"))
        #expect(!MediaDownloader.isWebURL("song.mp3"))
        #expect(!MediaDownloader.isWebURL("youtu.be/x"))
    }

    // MARK: Arguments & parsing

    @Test func argumentsDownloadOneVideoIntoTheFolder() throws {
        let url = try #require(URL(string: "https://www.youtube.com/watch?v=x&list=y"))
        let folder = URL(fileURLWithPath: "/tmp/My Music", isDirectory: true)
        let plain = MediaDownloader.arguments(for: url, folder: folder, ffmpeg: nil)
        #expect(plain.contains("--no-playlist"))
        #expect(!plain.contains("-x"))
        #expect(plain.suffix(2) == ["--", url.absoluteString])
        let folderIndex = try #require(plain.firstIndex(of: "-P"))
        #expect(plain[folderIndex + 1] == "/tmp/My Music")

        let converting = MediaDownloader.arguments(for: url, folder: folder, ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))
        let extract = try #require(converting.firstIndex(of: "-x"))
        #expect(Array(converting[extract...].prefix(5)) == ["-x", "--audio-format", "m4a", "--ffmpeg-location", "/opt/homebrew/bin/ffmpeg"])
    }

    @Test func parsesYtDlpLines() {
        #expect(MediaDownloader.parse(line: "bv-progress 1024 309288 NA") == .progress(downloaded: 1024, total: 309288))
        #expect(MediaDownloader.parse(line: "bv-progress 512 NA 2048.5") == .progress(downloaded: 512, total: 2048.5))
        #expect(MediaDownloader.parse(line: "bv-progress NA 309157 NA") == .progress(downloaded: nil, total: 309157))
        #expect(MediaDownloader.parse(line: "bv-title jNQXAC9IVRw Me at the zoo") == .info(id: "jNQXAC9IVRw", title: "Me at the zoo"))
        #expect(MediaDownloader.parse(line: "bv-title abc  Two  spaces ") == .info(id: "abc", title: " Two  spaces "))
        #expect(MediaDownloader.parse(line: "bv-file /a/Me at the zoo [jNQXAC9IVRw].m4a") == .file(URL(fileURLWithPath: "/a/Me at the zoo [jNQXAC9IVRw].m4a")))
        #expect(MediaDownloader.parse(line: "ERROR: [youtube] aaaaaaaaaaa: This video is unavailable") == .error("This video is unavailable"))
        #expect(MediaDownloader.parse(line: "\u{1B}[0;31mERROR:\u{1B}[0m Unable to download") == .error("Unable to download"))
        #expect(MediaDownloader.parse(line: "[download] Destination: x.m4a") == nil)
        #expect(MediaDownloader.parse(line: "WARNING: [youtube] something") == nil)
    }

    // MARK: Tool lookup

    @Test func toolLookupOrder() throws {
        let root = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        func makeTool(_ dir: String, executable: Bool = true) throws -> URL {
            let folder = root.appendingPathComponent(dir, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("yt-dlp")
            try "#!/bin/sh\necho 2026.01.01\n".write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
            return url
        }
        let notExecutable = try makeTool("a", executable: false)
        let brew = try makeTool("b")
        let managed = try makeTool("managed")
        let custom = try makeTool("custom")
        let dirs = [notExecutable, brew].map { $0.deletingLastPathComponent() }
        var locator = ToolLocator(searchDirectories: dirs, managedDirectory: managed.deletingLastPathComponent())

        #expect(locator.locate(.ytDlp) == brew)
        #expect(!locator.isManaged(brew))
        try fm.removeItem(at: brew)
        #expect(locator.locate(.ytDlp) == managed)
        #expect(locator.isManaged(managed))
        #expect(locator.locate(.ffmpeg) == nil)

        locator.overrides[.ytDlp] = custom
        #expect(locator.locate(.ytDlp) == custom)
        // An invalid override means "not found", not a silent fallback.
        locator.overrides[.ytDlp] = root.appendingPathComponent("missing/yt-dlp")
        #expect(locator.locate(.ytDlp) == nil)

        let path = locator.environment(base: ["PATH": "/usr/bin"])["PATH"] ?? ""
        #expect(path.hasPrefix(notExecutable.deletingLastPathComponent().path))
        #expect(path.contains(managed.deletingLastPathComponent().path))
        #expect(path.hasSuffix("/sbin"))
    }

    @Test func reportsToolVersions() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = try FakeYtDlp.write(in: dir, body: "echo 2026.11.23")
        let locator = ToolLocator(searchDirectories: [], managedDirectory: dir)
        #expect(await locator.version(of: .ytDlp, at: tool) == "2026.11.23")
        #expect(ExternalTool.ffmpeg.parseVersion(["ffmpeg version 9.1 Copyright (c) 2000-2026"]) == "9.1")
        #expect(ExternalTool.deno.parseVersion(["deno 2.5.6 (stable, release, aarch64-apple-darwin)", "v8 14.0"]) == "2.5.6")
    }

    @Test func checksumListing() {
        let sums = """
        e8665ed64d6b9172773e812f891fb707a0cb1ee8d9ef4fc1acb00cabee4c5256  yt-dlp
        43fc87fc581f64b48c366ce20b9cacb9c2949cc1ac4b9eca56fe25ac52dbb63b  yt-dlp_macos.zip
        57654854886D0398A798895AADF5173E2749FBB5E249B9F3728022AB376E11FB *yt-dlp_macos
        """
        #expect(YTDLPInstaller.expectedHash(in: sums, for: "yt-dlp_macos") == "57654854886d0398a798895aadf5173e2749fbb5e249b9f3728022ab376e11fb")
        #expect(YTDLPInstaller.expectedHash(in: sums, for: "yt-dlp_linux") == nil)
        #expect(YTDLPInstaller.expectedHash(in: "nothing here", for: "yt-dlp_macos") == nil)
    }

    // MARK: Running yt-dlp (fake)

    @Test func downloadsIntoTheFolder() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.wav")
        try Data(repeating: 1, count: 1000).write(to: source)
        let tool = try FakeYtDlp.succeeding(in: dir, copying: source)
        let folder = dir.appendingPathComponent("Downloads/Bass", isDirectory: true)
        let updates = Collector<DownloadProgress>()

        let file = try await MediaDownloader(ytDlp: tool).download(
            try #require(URL(string: "https://youtu.be/abc123")), to: folder
        ) { updates.append($0) }

        #expect(file.lastPathComponent == "Fake Song [abc123].wav")
        #expect(file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let values = updates.values
        #expect(values.first?.stage == .fetchingInfo)
        #expect(values.contains { $0.title == "Fake Song" })
        let fractions = values.compactMap(\.fraction)
        #expect(fractions == fractions.sorted())
        #expect(fractions.last == 1)
    }

    @Test func reportsYtDlpErrors() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = try FakeYtDlp.write(in: dir, body: """
        echo "WARNING: [youtube] something odd" >&2
        echo "ERROR: [youtube] aaaaaaaaaaa: This video is unavailable" >&2
        exit 1
        """)
        await #expect(throws: MediaDownloadError.failed("This video is unavailable")) {
            try await MediaDownloader(ytDlp: tool).download(URL(string: "https://youtu.be/aaaaaaaaaaa")!, to: dir)
        }
    }

    @Test func rejectsFormatsTheAppCantOpen() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.webm")
        try Data(repeating: 1, count: 10).write(to: source)
        let tool = try FakeYtDlp.succeeding(in: dir, copying: source)
        await #expect(throws: MediaDownloadError.unsupportedFormat("webm")) {
            try await MediaDownloader(ytDlp: tool).download(URL(string: "https://youtu.be/abc123")!, to: dir.appendingPathComponent("out"))
        }
    }

    @Test func findsAnAlreadyDownloadedFileWithoutAReport() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("Old Song [xyz].m4a"))
        try Data([1]).write(to: folder.appendingPathComponent("Other [abc].m4a"))
        let tool = try FakeYtDlp.write(in: dir, body: "echo \"bv-title xyz Old Song\"")
        let file = try await MediaDownloader(ytDlp: tool).download(URL(string: "https://youtu.be/xyz")!, to: folder)
        #expect(file.lastPathComponent == "Old Song [xyz].m4a")
    }

    @Test func cancellingTerminatesYtDlp() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pid")
        let tool = try FakeYtDlp.write(in: dir, body: """
        echo $$ > "\(pidFile.path)"
        echo "bv-title slow Slow Song"
        exec sleep 30
        """)
        let started = Date()
        let task = Task {
            try await MediaDownloader(ytDlp: tool).download(URL(string: "https://youtu.be/slow")!, to: dir)
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 10)
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) != 0, "yt-dlp should be gone")
    }

    @Test func processRunnerStreamsLinesFromBothPipes() async throws {
        let lines = Collector<String>()
        let result = try await ProcessRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'one\\ntwo\\rthree'; echo oops >&2; exit 3"]
        ) { _, line in lines.append(line) }
        #expect(result.status == 3)
        #expect(result.stdoutTail == ["one", "two", "three"])
        #expect(result.stderrTail == ["oops"])
        #expect(Set(lines.values) == ["one", "two", "three", "oops"])
    }

    // MARK: Real network (opt-in: BV_NETWORK_TESTS=1)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BV_NETWORK_TESTS"] == "1"))
    func installsTheRealYtDlp() async throws {
        let dir = try FakeYtDlp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = YTDLPInstaller(directory: dir)
        let fractions = Collector<Double>()
        let tag = try await installer.install { fractions.append($0) }
        #expect(installer.isInstalled)
        #expect(fractions.values.last == 1)
        let locator = ToolLocator(searchDirectories: [], managedDirectory: dir)
        #expect(locator.locate(.ytDlp) == installer.executableURL)
        #expect(await locator.version(of: .ytDlp) == tag)

        // The managed copy downloads a real (19 s, public) video, with ffmpeg/deno from the usual places.
        let tools = ToolLocator(managedDirectory: dir, overrides: [.ytDlp: installer.executableURL])
        let downloader = try #require(MediaDownloader(locator: tools))
        let file = try await downloader.download(
            try #require(URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")),
            to: dir.appendingPathComponent("out", isDirectory: true)
        )
        #expect(file.lastPathComponent.contains("[jNQXAC9IVRw]"))
        #expect(MediaDownloader.readableExtensions.contains(file.pathExtension))
        let audio = try AudioLoader.loadMono(url: file)
        #expect(abs(Double(audio.samples.count) / audio.sampleRate - 19) < 1)
    }
}
