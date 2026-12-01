import Foundation

public enum YTDLPInstallError: Error, LocalizedError, Equatable {
    case releaseLookupFailed
    case checksumMissing
    case checksumMismatch
    case downloadFailed(Int)
    case updateFailed(String)

    public var errorDescription: String? {
        switch self {
        case .releaseLookupFailed: "Couldn’t find the latest yt-dlp release on GitHub."
        case .checksumMissing: "The yt-dlp release has no checksum for the macOS build."
        case .checksumMismatch: "The downloaded yt-dlp is damaged (checksum mismatch). Please try again."
        case .downloadFailed(let status): "Downloading yt-dlp failed (HTTP \(status))."
        case .updateFailed(let message): "Updating yt-dlp failed: \(message)"
        }
    }
}

/// Installs the standalone `yt-dlp_macos` build (universal) from the latest GitHub release into the
/// app-managed tools directory, verified against that release's `SHA2-256SUMS`.
///
/// Not pinned on purpose: YouTube changes often and an old yt-dlp stops working within weeks.
public struct YTDLPInstaller: Sendable {
    public static let assetName = "yt-dlp_macos"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!
    /// Approximate size, for progress when the server doesn't send a length.
    static let approximateByteCount: Int64 = 38_000_000

    public let directory: URL

    public init(directory: URL = ToolLocator.defaultManagedDirectory) {
        self.directory = directory
    }

    public var executableURL: URL { directory.appendingPathComponent(ExternalTool.ytDlp.executableName) }
    public var isInstalled: Bool { ToolLocator.isExecutable(executableURL) }

    /// Downloads, verifies and installs the latest release. Returns its version tag.
    @discardableResult
    public func install(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        // 1. Latest release tag (one tag for both files, so they always match).
        var request = URLRequest(url: Self.latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (releaseData, releaseResponse) = try await URLSession.shared.data(for: request)
        guard (releaseResponse as? HTTPURLResponse)?.statusCode == 200,
              let tag = try? JSONDecoder().decode(Release.self, from: releaseData).tagName,
              !tag.isEmpty, !tag.contains("/")
        else { throw YTDLPInstallError.releaseLookupFailed }
        let base = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/")!

        // 2. Checksums.
        let (sumsData, sumsResponse) = try await URLSession.shared.data(from: base.appendingPathComponent("SHA2-256SUMS"))
        try Self.check(sumsResponse)
        guard let expected = Self.expectedHash(in: String(decoding: sumsData, as: UTF8.self), for: Self.assetName) else {
            throw YTDLPInstallError.checksumMissing
        }

        // 3. Binary, with progress.
        let delegate = DownloadProgressDelegate(expected: Self.approximateByteCount, progress: progress)
        let (downloaded, response) = try await URLSession.shared.download(from: base.appendingPathComponent(Self.assetName), delegate: delegate)
        try Self.check(response)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".yt-dlp-\(UUID().uuidString)")
        try fm.moveItem(at: downloaded, to: staging)
        defer { try? fm.removeItem(at: staging) }

        // 4. Verify, make executable, move into place.
        guard try ModelStore.sha256(of: staging) == expected else { throw YTDLPInstallError.checksumMismatch }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging.path)
        if fm.fileExists(atPath: executableURL.path) {
            _ = try fm.replaceItemAt(executableURL, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: executableURL)
        }
        progress(1)
        return tag
    }

    /// Self-updates the managed copy (`yt-dlp -U`). Returns yt-dlp's summary line.
    @discardableResult
    public func update(environment: [String: String]? = nil) async throws -> String {
        let result = try await ProcessRunner.run(executableURL, arguments: ["-U"], environment: environment)
        let errorLine = result.stderrTail.last { $0.hasPrefix("ERROR:") }
        guard result.status == 0, errorLine == nil else {
            throw YTDLPInstallError.updateFailed(errorLine.map { MediaDownloader.cleanError(String($0.dropFirst("ERROR:".count))) }
                ?? result.stderrTail.last ?? "exit status \(result.status)")
        }
        return result.stdoutTail.last ?? "yt-dlp is up to date"
    }

    /// The SHA-256 for `asset` in a `sha256sum`-style listing (`<hex>  <name>` per line).
    static func expectedHash(in sums: String, for asset: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 2 else { continue }
            let name = fields[1].hasPrefix("*") ? fields[1].dropFirst() : fields[1]
            let hash = fields[0].lowercased()
            if name == asset, hash.count == 64, hash.allSatisfy(\.isHexDigit) { return hash }
        }
        return nil
    }

    private static func check(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return }
        guard status == 200 else { throw YTDLPInstallError.downloadFailed(status) }
    }

    private struct Release: Decodable {
        var tagName: String
        enum CodingKeys: String, CodingKey { case tagName = "tag_name" }
    }
}
