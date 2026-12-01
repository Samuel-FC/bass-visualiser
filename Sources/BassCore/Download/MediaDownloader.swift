import Foundation

/// Progress of a web download, for the UI.
public struct DownloadProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        case fetchingInfo
        case downloading
        case converting
    }

    public var stage: Stage
    /// 0…1 while downloading; nil when indeterminate.
    public var fraction: Double?
    /// The video title, once known.
    public var title: String?

    public init(stage: Stage, fraction: Double? = nil, title: String? = nil) {
        self.stage = stage
        self.fraction = fraction
        self.title = title
    }

    public var summary: String {
        switch stage {
        case .fetchingInfo: "Fetching video info…"
        case .downloading: fraction.map { "Downloading audio… \(Int(($0 * 100).rounded(.down)))%" } ?? "Downloading audio…"
        case .converting: "Converting to M4A…"
        }
    }
}

public enum MediaDownloadError: Error, LocalizedError, Equatable {
    case invalidURL
    case toolMissing
    case failed(String)
    case noOutputFile
    case unsupportedFormat(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "That doesn’t look like a web address. Paste a full link such as https://www.youtube.com/watch?v=…"
        case .toolMissing:
            "yt-dlp isn’t installed. Download it in Settings, or install it with Homebrew (brew install yt-dlp)."
        case .failed(let message):
            "yt-dlp couldn’t download this: \(message)"
        case .noOutputFile:
            "yt-dlp finished but didn’t report a downloaded file."
        case .unsupportedFormat(let ext):
            "The download is a .\(ext) file, which can’t be opened. Install ffmpeg (brew install ffmpeg) so downloads are converted to M4A."
        }
    }
}

/// Downloads the audio of a YouTube video (or anything else yt-dlp supports) into a folder.
///
/// yt-dlp prints machine-readable lines for us: `bv-title <id> <title>` before the download,
/// `bv-progress <done> <total> <estimate>` while downloading and `bv-file <path>` at the end
/// (also when the file was already downloaded).
public struct MediaDownloader: Sendable {
    public var ytDlp: URL
    public var ffmpeg: URL?
    public var environment: [String: String]?

    /// Extensions the app can open (see `AppModel.supportedTypes`).
    public static let readableExtensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "flac"]

    public init(ytDlp: URL, ffmpeg: URL? = nil, environment: [String: String]? = nil) {
        self.ytDlp = ytDlp
        self.ffmpeg = ffmpeg
        self.environment = environment
    }

    /// Uses the tools `locator` finds; nil when yt-dlp is missing.
    public init?(locator: ToolLocator) {
        guard let ytDlp = locator.locate(.ytDlp) else { return nil }
        self.init(ytDlp: ytDlp, ffmpeg: locator.locate(.ffmpeg), environment: locator.environment())
    }

    /// Interprets typed or pasted text as a web URL. Adds `https://` when the scheme is missing
    /// (`youtu.be/…`, `www.youtube.com/…`); rejects non-web schemes and hosts without a dot.
    public static func normalizedURL(_ text: String) -> URL? {
        var string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty, !string.contains(where: \.isWhitespace) else { return nil }
        if !string.contains("://") {
            guard !string.lowercased().hasPrefix("file:") else { return nil }
            string = "https://" + string
        }
        guard let components = URLComponents(string: string),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              // No user info: video links never have it, and "mailto:a@b.com" would otherwise parse as one.
              components.user == nil, components.password == nil
        else { return nil }
        return components.url
    }

    /// True for an explicit http(s) URL (used where local paths are also accepted).
    public static func isWebURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        return (lower.hasPrefix("http://") || lower.hasPrefix("https://")) && normalizedURL(text) != nil
    }

    static let fileTemplate = "%(title).180B [%(id)s].%(ext)s"

    public static func arguments(for url: URL, folder: URL, ffmpeg: URL?) -> [String] {
        var arguments = [
            "--no-playlist", "--no-simulate", "--progress", "--newline", "--no-colors", "--no-mtime",
            "-f", "bestaudio[ext=m4a]/bestaudio/best",
        ]
        if let ffmpeg {
            arguments += ["-x", "--audio-format", "m4a", "--ffmpeg-location", ffmpeg.path]
        }
        arguments += [
            "-P", folder.path,
            "-o", fileTemplate,
            "--progress-template",
            "download:bv-progress %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
            "--print", "before_dl:bv-title %(id)s %(title)s",
            "--print", "after_move:bv-file %(filepath)s",
            "--", url.absoluteString,
        ]
        return arguments
    }

    public enum Event: Sendable, Equatable {
        case progress(downloaded: Double?, total: Double?)
        case info(id: String, title: String)
        case file(URL)
        case error(String)
    }

    public static func parse(line raw: String) -> Event? {
        let line = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        if line.hasPrefix("bv-progress ") {
            let values = line.dropFirst("bv-progress ".count).split(separator: " ").map { Double($0) }
            guard values.count == 3 else { return nil }
            return .progress(downloaded: values[0], total: values[1] ?? values[2])
        }
        if line.hasPrefix("bv-title ") {
            let parts = line.dropFirst("bv-title ".count).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard let id = parts.first, !id.isEmpty else { return nil }
            return .info(id: String(id), title: parts.count > 1 ? String(parts[1]) : "")
        }
        if line.hasPrefix("bv-file ") {
            let path = String(line.dropFirst("bv-file ".count))
            guard path.hasPrefix("/") else { return nil }
            return .file(URL(fileURLWithPath: path))
        }
        if line.hasPrefix("ERROR:") {
            return .error(cleanError(String(line.dropFirst("ERROR:".count))))
        }
        return nil
    }

    /// "[youtube] abc123: This video is unavailable" → "This video is unavailable".
    static func cleanError(_ message: String) -> String {
        var text = message.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            text = text[text.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if let colon = text.range(of: ": "), !text[..<colon.lowerBound].contains(" ") {
                text = String(text[colon.upperBound...])
            }
        }
        return text
    }

    /// Downloads the audio of `url` into `folder` (created if needed) and returns the file.
    public func download(
        _ url: URL,
        to folder: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = ParseState(converts: ffmpeg != nil)
        progress(DownloadProgress(stage: .fetchingInfo))
        let result = try await ProcessRunner.run(
            ytDlp,
            arguments: Self.arguments(for: url, folder: folder, ffmpeg: ffmpeg),
            environment: environment,
            currentDirectory: folder
        ) { _, line in
            guard let event = Self.parse(line: line), let update = state.apply(event) else { return }
            progress(update)
        }
        let outcome = state.outcome
        guard result.status == 0 else {
            let message = outcome.error ?? result.stderrTail.last.map(Self.cleanError) ?? "exit status \(result.status)"
            throw MediaDownloadError.failed(message)
        }
        let reported = outcome.file.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        guard let file = reported ?? outcome.id.flatMap({ Self.existingDownload(id: $0, in: folder) }) else {
            throw MediaDownloadError.noOutputFile
        }
        guard Self.readableExtensions.contains(file.pathExtension.lowercased()) else {
            throw MediaDownloadError.unsupportedFormat(file.pathExtension)
        }
        return file
    }

    /// The newest readable file in `folder` whose name carries `[<id>]` (our output template).
    static func existingDownload(id: String, in folder: URL) -> URL? {
        let marker = "[\(id)]"
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return files
            .filter { $0.lastPathComponent.contains(marker) && readableExtensions.contains($0.pathExtension.lowercased()) }
            .max { modified($0) < modified($1) }
    }
}

/// Collects what yt-dlp reported (output arrives on pipe threads).
private final class ParseState: @unchecked Sendable {
    private let lock = NSLock()
    private let converts: Bool
    private var id: String?
    private var title: String?
    private var file: URL?
    private var error: String?
    private var lastFraction = -1.0

    init(converts: Bool) {
        self.converts = converts
    }

    var outcome: (id: String?, file: URL?, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (id, file, error)
    }

    /// Records `event`; returns a progress update worth showing, if any.
    func apply(_ event: MediaDownloader.Event) -> DownloadProgress? {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .info(let id, let title):
            self.id = id
            self.title = title.isEmpty ? nil : title
            return DownloadProgress(stage: .downloading, title: self.title)
        case .progress(let downloaded?, let total?) where total > 0:
            let fraction = min(1, max(0, downloaded / total))
            if fraction >= 1, converts {
                lastFraction = 1
                return DownloadProgress(stage: .converting, title: title)
            }
            // Throttle to whole percents; never go backwards (e.g. a second format starting at 0).
            guard fraction >= 1 || fraction >= lastFraction + 0.01 else { return nil }
            lastFraction = fraction
            return DownloadProgress(stage: .downloading, fraction: fraction, title: title)
        case .progress:
            return nil
        case .file(let url):
            file = url
            return nil
        case .error(let message):
            error = message
            return nil
        }
    }
}
