import Foundation

/// Command-line tools used to download audio from the web.
public enum ExternalTool: String, CaseIterable, Sendable, Identifiable {
    /// Downloads the audio (required).
    case ytDlp = "yt-dlp"
    /// Converts downloads to M4A (optional: without it only native M4A audio can be opened).
    case ffmpeg
    /// JavaScript runtime yt-dlp uses for YouTube's player challenges (optional, but some videos fail without it).
    case deno

    public var id: String { rawValue }
    public var executableName: String { rawValue }

    var versionArguments: [String] { self == .ffmpeg ? ["-version"] : ["--version"] }

    /// Extracts a short version string from the tool's version output.
    func parseVersion(_ lines: [String]) -> String? {
        guard let first = lines.lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty })
        else { return nil }
        let words = first.split(separator: " ")
        switch self {
        case .ytDlp:
            return first
        case .ffmpeg: // "ffmpeg version 9.1 Copyright (c) …"
            return words.count > 2 && words[1] == "version" ? String(words[2]) : first
        case .deno: // "deno 2.5.6 (stable, release, aarch64-apple-darwin)"
            return words.count > 1 ? String(words[1]) : first
        }
    }
}

/// Finds external tools. An app launched from Finder only has `/usr/bin:/bin:…` on its PATH, so
/// Homebrew and other usual install locations are searched explicitly.
///
/// Lookup order: the user's override (exclusive: an invalid override means "not found"), the search
/// directories, then the app-managed copy in Application Support.
public struct ToolLocator: Sendable, Equatable {
    public var searchDirectories: [URL]
    public var managedDirectory: URL
    public var overrides: [ExternalTool: URL]

    public init(
        searchDirectories: [URL] = ToolLocator.defaultSearchDirectories,
        managedDirectory: URL = ToolLocator.defaultManagedDirectory,
        overrides: [ExternalTool: URL] = [:]
    ) {
        self.searchDirectories = searchDirectories
        self.managedDirectory = managedDirectory
        self.overrides = overrides
    }

    /// Homebrew (Apple silicon, Intel), MacPorts, pipx/user installs, then this process's PATH.
    public static var defaultSearchDirectories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var paths = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", home + "/.local/bin", home + "/bin"]
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let path = String(dir)
            if !path.isEmpty, !paths.contains(path) { paths.append(path) }
        }
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// `~/Library/Application Support/Bass visualiser/Tools`, where the app installs its own yt-dlp.
    public static var defaultManagedDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Bass visualiser/Tools", isDirectory: true)
    }

    public func managedURL(for tool: ExternalTool) -> URL {
        managedDirectory.appendingPathComponent(tool.executableName)
    }

    public func locate(_ tool: ExternalTool) -> URL? {
        if let override = overrides[tool] {
            return Self.isExecutable(override) ? override : nil
        }
        for directory in searchDirectories {
            let candidate = directory.appendingPathComponent(tool.executableName)
            if Self.isExecutable(candidate) { return candidate }
        }
        let managed = managedURL(for: tool)
        return Self.isExecutable(managed) ? managed : nil
    }

    /// True when `url` is the app-managed copy (which the app can update itself).
    public func isManaged(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == managedDirectory.standardizedFileURL.path
    }

    public static func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }

    /// Environment for child processes. PATH covers the found tools and the usual install locations,
    /// so yt-dlp finds ffmpeg and deno even when the app was launched from Finder.
    public func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var paths: [String] = []
        func add(_ path: String) {
            if !path.isEmpty, !paths.contains(path) { paths.append(path) }
        }
        for tool in ExternalTool.allCases {
            if let url = locate(tool) { add(url.deletingLastPathComponent().path) }
        }
        searchDirectories.forEach { add($0.path) }
        add(managedDirectory.path)
        (base["PATH"] ?? "").split(separator: ":").forEach { add(String($0)) }
        ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].forEach(add)
        var environment = base
        environment["PATH"] = paths.joined(separator: ":")
        return environment
    }

    /// Runs the tool's version command (a standalone yt-dlp can take a few seconds on first run).
    public func version(of tool: ExternalTool, at url: URL? = nil) async -> String? {
        guard let executable = url ?? locate(tool),
              let result = try? await ProcessRunner.run(executable, arguments: tool.versionArguments, environment: environment()),
              result.status == 0
        else { return nil }
        return tool.parseVersion(result.stdoutTail)
    }
}
