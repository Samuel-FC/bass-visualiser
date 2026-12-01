import AppKit
import BassCore
import Foundation

/// Persisted download preferences (also read by the headless CLI).
enum DownloadPreferences {
    static let folderKey = "downloadFolderPath"
    static let ytDlpKey = "ytDlpPath"

    /// `~/Music/Bass visualiser`, created on first download.
    static var defaultFolder: URL {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory: true)
        return music.appendingPathComponent("Bass visualiser", isDirectory: true)
    }

    static func folder(in defaults: UserDefaults) -> URL {
        guard let path = defaults.string(forKey: folderKey), !path.isEmpty else { return defaultFolder }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    static func setFolder(_ url: URL, in defaults: UserDefaults) {
        if url.standardizedFileURL.path == defaultFolder.standardizedFileURL.path {
            defaults.removeObject(forKey: folderKey)
        } else {
            defaults.set(url.path, forKey: folderKey)
        }
    }

    static func ytDlpOverride(in defaults: UserDefaults) -> URL? {
        guard let path = defaults.string(forKey: ytDlpKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func setYtDlpOverride(_ url: URL?, in defaults: UserDefaults) {
        if let url { defaults.set(url.path, forKey: ytDlpKey) } else { defaults.removeObject(forKey: ytDlpKey) }
    }
}

extension AppModel {
    struct ToolStatus: Equatable {
        var ytDlp: URL?
        var ytDlpVersion: String?
        /// The copy in Application Support that the app installed (and can update).
        var ytDlpIsManaged = false
        var ffmpeg: URL?
        var deno: URL?
    }

    enum DownloadState: Equatable {
        case idle
        case running(DownloadProgress)
        case failed(String)
    }

    var isDownloading: Bool {
        if case .running = downloadState { return true }
        return false
    }

    var toolLocator: ToolLocator {
        var locator = baseToolLocator
        if let ytDlpOverride { locator.overrides[.ytDlp] = ytDlpOverride }
        return locator
    }

    var downloadFolderDisplayPath: String {
        (downloadFolder.path as NSString).abbreviatingWithTildeInPath
    }

    var isDefaultDownloadFolder: Bool {
        downloadFolder.standardizedFileURL.path == DownloadPreferences.defaultFolder.standardizedFileURL.path
    }

    // MARK: - Tools

    /// Re-locates yt-dlp, ffmpeg and deno (cheap file checks). `checkVersion` also asks yt-dlp for its
    /// version in the background.
    func refreshTools(checkVersion: Bool = false) {
        let locator = toolLocator
        let ytDlp = locator.locate(.ytDlp)
        let status = ToolStatus(
            ytDlp: ytDlp,
            ytDlpVersion: ytDlp == tools.ytDlp ? tools.ytDlpVersion : nil,
            ytDlpIsManaged: ytDlp.map(locator.isManaged) ?? false,
            ffmpeg: locator.locate(.ffmpeg),
            deno: locator.locate(.deno)
        )
        if status != tools { tools = status }
        guard checkVersion, let ytDlp else { return }
        Task { [weak self] in
            let version = await locator.version(of: .ytDlp, at: ytDlp)
            guard let self, self.tools.ytDlp == ytDlp else { return }
            self.tools.ytDlpVersion = version ?? "unknown"
        }
    }

    /// Downloads and installs the standalone yt-dlp into Application Support.
    func installYtDlp() {
        guard ytDlpInstallProgress == nil else { return }
        ytDlpInstallProgress = 0
        toolMessage = nil
        let installer = YTDLPInstaller(directory: baseToolLocator.managedDirectory)
        Task { [weak self] in
            do {
                let tag = try await installer.install { fraction in
                    Task { @MainActor in
                        if self?.ytDlpInstallProgress != nil { self?.ytDlpInstallProgress = fraction }
                    }
                }
                guard let self else { return }
                self.ytDlpInstallProgress = nil
                // A broken custom path would hide the new copy.
                if let override = self.ytDlpOverride, !ToolLocator.isExecutable(override) { self.ytDlpOverride = nil }
                self.toolMessage = "Installed yt-dlp \(tag)."
                self.refreshTools(checkVersion: true)
                if case .failed = self.downloadState { self.downloadState = .idle }
            } catch {
                self?.ytDlpInstallProgress = nil
                self?.toolMessage = "Couldn’t install yt-dlp: \(error.localizedDescription)"
            }
        }
    }

    /// Self-updates the app-managed yt-dlp (`yt-dlp -U`).
    func updateYtDlp() {
        guard let ytDlp = tools.ytDlp, tools.ytDlpIsManaged, !isUpdatingYtDlp else { return }
        isUpdatingYtDlp = true
        toolMessage = nil
        let installer = YTDLPInstaller(directory: ytDlp.deletingLastPathComponent())
        let environment = toolLocator.environment()
        Task { [weak self] in
            let message: String
            do {
                message = try await installer.update(environment: environment)
            } catch {
                message = error.localizedDescription
            }
            guard let self else { return }
            self.isUpdatingYtDlp = false
            self.toolMessage = message
            self.tools.ytDlpVersion = nil
            self.refreshTools(checkVersion: true)
        }
    }

    func chooseYtDlpExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose yt-dlp"
        panel.message = "Select the yt-dlp executable to use for downloads."
        panel.prompt = "Use"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        // Keep e.g. /opt/homebrew/bin/yt-dlp rather than the versioned Cellar path it links to.
        panel.resolvesAliases = false
        panel.directoryURL = tools.ytDlp?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ToolLocator.isExecutable(url) else {
            toolMessage = "“\(url.lastPathComponent)” isn’t an executable file."
            return
        }
        toolMessage = nil
        ytDlpOverride = url
    }

    // MARK: - Download folder

    func chooseDownloadFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Download Folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let exists = FileManager.default.fileExists(atPath: downloadFolder.path)
        panel.directoryURL = exists ? downloadFolder : downloadFolder.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        downloadFolder = url
    }

    func revealDownloadFolder() {
        do {
            try FileManager.default.createDirectory(at: downloadFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(downloadFolder)
        } catch {
            errorMessage = "Couldn’t create the download folder: \(error.localizedDescription)"
        }
    }

    func resetDownloadFolder() {
        downloadFolder = DownloadPreferences.defaultFolder
    }

    // MARK: - Downloading

    /// Shows the URL sheet, pre-filled with `text` or a link on the clipboard.
    func presentURLImport(_ text: String? = nil) {
        if let text {
            urlImportText = text
        } else if !isDownloading,
                  let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  MediaDownloader.isWebURL(pasted) {
            urlImportText = pasted
        }
        if case .failed = downloadState { downloadState = .idle }
        toolMessage = nil
        refreshTools()
        showURLImport = true
    }

    /// Downloads the audio behind a web link into `downloadFolder`, then opens it like a local file.
    func downloadAndOpen(_ text: String) {
        guard let url = MediaDownloader.normalizedURL(text) else {
            downloadState = .failed(MediaDownloadError.invalidURL.localizedDescription)
            return
        }
        refreshTools()
        guard let downloader = MediaDownloader(locator: toolLocator) else {
            downloadState = .failed(MediaDownloadError.toolMissing.localizedDescription)
            return
        }
        downloadTask?.cancel()
        let folder = downloadFolder
        downloadState = .running(DownloadProgress(stage: .fetchingInfo))
        downloadTask = Task { [weak self] in
            do {
                let file = try await downloader.download(url, to: folder) { progress in
                    Task { @MainActor in self?.reportDownload(progress) }
                }
                guard let self, !Task.isCancelled else { return }
                self.showURLImport = false
                self.urlImportText = ""
                self.open(url: file)
                self.downloadState = .idle
            } catch is CancellationError {
                // Cancelled by the user or superseded by another download.
            } catch {
                guard !Task.isCancelled else { return }
                self?.downloadState = .failed(error.localizedDescription)
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadState = .idle
    }

    private func reportDownload(_ progress: DownloadProgress) {
        guard isDownloading else { return }
        downloadState = .running(progress)
    }
}
