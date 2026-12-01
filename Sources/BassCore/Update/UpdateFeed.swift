import Foundation

/// A newer release the app can install.
public struct AvailableUpdate: Sendable, Equatable {
    public var version: AppVersion
    public var title: String
    /// Release notes (markdown), without the install instructions meant for the web page.
    public var notes: String
    public var pageURL: URL?
    public var dmgURL: URL
    public var checksumURL: URL?
    /// DMG size in bytes.
    public var size: Int64

    public init(version: AppVersion, title: String, notes: String, pageURL: URL?, dmgURL: URL, checksumURL: URL?, size: Int64) {
        self.version = version
        self.title = title
        self.notes = notes
        self.pageURL = pageURL
        self.dmgURL = dmgURL
        self.checksumURL = checksumURL
        self.size = size
    }
}

/// Where the app looks for new releases (a protocol so app tests can use a stub).
public protocol UpdateSource: Sendable {
    /// The latest published release, or nil when there is none.
    func latest() async throws -> AvailableUpdate?
}

public enum UpdateError: Error, LocalizedError, Equatable {
    case feedUnavailable(Int)
    case malformedFeed
    case checksumMissing
    case checksumMismatch
    case downloadFailed(Int)
    case mountFailed(String)
    case appMissing
    case invalidApp(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .feedUnavailable(let status): "GitHub didn’t answer the update check (HTTP \(status))."
        case .malformedFeed: "The release information from GitHub couldn’t be read."
        case .checksumMissing: "The release has no checksum, so the download can’t be verified."
        case .checksumMismatch: "The downloaded update is damaged (checksum mismatch). Please try again."
        case .downloadFailed(let status): "Downloading the update failed (HTTP \(status))."
        case .mountFailed(let message): "The update’s disk image couldn’t be opened: \(message)"
        case .appMissing: "The update’s disk image doesn’t contain the app."
        case .invalidApp(let reason): "The downloaded app failed verification (\(reason))."
        case .installFailed(let message): "The update couldn’t be installed: \(message)"
        }
    }
}

/// Reads the latest release of the app's GitHub repository (public repo, no token needed).
/// The release workflow publishes `BassVisualiser-<version>.dmg` and `<dmg>.sha256` assets.
public struct GitHubReleaseFeed: UpdateSource {
    public static let defaultRepository = "Samuel-FC/bass-visualiser"
    /// Everything after this marker in the release body is for the web page only (install instructions).
    public static let notesMarker = "<!-- install-notes -->"

    public var repository: String

    public init(repository: String = GitHubReleaseFeed.defaultRepository) {
        self.repository = repository
    }

    public var latestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    public func latest() async throws -> AvailableUpdate? {
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status == 404 { return nil } // no release published yet
        guard status == 200 else { throw UpdateError.feedUnavailable(status) }
        return try Self.parse(data)
    }

    /// Parses a GitHub "release" object. Returns nil for drafts, prereleases, unparseable tags or a
    /// release without a DMG.
    public static func parse(_ data: Data) throws -> AvailableUpdate? {
        let release: Release
        do {
            release = try JSONDecoder().decode(Release.self, from: data)
        } catch {
            throw UpdateError.malformedFeed
        }
        guard release.draft != true, release.prerelease != true, let version = AppVersion(release.tagName),
              let dmg = release.assets.first(where: { $0.name.hasPrefix("BassVisualiser-") && $0.name.hasSuffix(".dmg") })
        else { return nil }
        let checksum = release.assets.first { $0.name == dmg.name + ".sha256" }
        let title = release.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Bass visualiser \(version)"
        return AvailableUpdate(
            version: version,
            title: title,
            notes: notes(from: release.body ?? ""),
            pageURL: release.htmlURL,
            dmgURL: dmg.url,
            checksumURL: checksum?.url,
            size: dmg.size
        )
    }

    static func notes(from body: String) -> String {
        var text = body.replacingOccurrences(of: "\r\n", with: "\n")
        if let marker = text.range(of: notesMarker) { text = String(text[..<marker.lowerBound]) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The hash from `shasum -a 256` output (`<hex>  <path>`; the path is a CI path, so it's ignored).
    public static func checksum(in text: String) -> String? {
        guard let first = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let hash = first.lowercased()
        return hash.count == 64 && hash.allSatisfy(\.isHexDigit) ? hash : nil
    }

    private struct Release: Decodable {
        var tagName: String
        var name: String?
        var body: String?
        var htmlURL: URL?
        var draft: Bool?
        var prerelease: Bool?
        var assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name, body, draft, prerelease, assets
            case htmlURL = "html_url"
        }
    }

    private struct Asset: Decodable {
        var name: String
        var size: Int64
        var url: URL

        enum CodingKeys: String, CodingKey {
            case name, size
            case url = "browser_download_url"
        }
    }
}
