import AppKit
import BassCore
import Observation

/// Checks GitHub Releases for a newer version and installs it (download → verify → swap → relaunch).
/// Owned by `AppModel` (`model.updater`).
@MainActor
@Observable
final class UpdateController {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(AvailableUpdate)
        case downloading(AvailableUpdate, fraction: Double)
        case installing(AvailableUpdate)
        /// The app can't replace itself here; the verified DMG was opened in Finder instead.
        case manualInstall(AvailableUpdate, problem: String)
        case failed(String)
    }

    enum Keys {
        static let automatic = "checkForUpdatesAutomatically"
        static let lastCheck = "lastUpdateCheck"
        static let skipped = "skippedUpdateVersion"
    }

    static let checkInterval: TimeInterval = 24 * 3600

    var state: State = .idle
    var showSheet = false
    var automaticallyChecks: Bool {
        didSet { defaults.set(automaticallyChecks, forKey: Keys.automatic) }
    }
    private(set) var lastCheck: Date?
    private(set) var skippedVersion: String?

    /// Nil when not running from an app bundle (`swift run`, tests): updates are then unavailable.
    let currentVersion: AppVersion?
    let currentBuild: String?
    let bundleURL: URL?
    let bundleID: String?
    let releasesPage: URL

    @ObservationIgnored let source: UpdateSource
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Runs right before the app quits to install (AppModel saves pending edits).
    @ObservationIgnored var prepareForRelaunch: () -> Void = {}
    @ObservationIgnored var terminate: () -> Void = { NSApp.terminate(nil) }
    /// Reopen the app after the swap (off for the `--install-update` dev flag).
    @ObservationIgnored var relaunchAfterInstall = true

    init(
        source: UpdateSource = GitHubReleaseFeed(),
        defaults: UserDefaults = .standard,
        currentVersion: AppVersion?,
        currentBuild: String? = nil,
        bundleURL: URL?,
        bundleID: String?,
        releasesPage: URL = GitHubReleaseFeed().releasesPageURL
    ) {
        self.source = source
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.bundleURL = bundleURL
        self.bundleID = bundleID
        self.releasesPage = releasesPage
        automaticallyChecks = defaults.object(forKey: Keys.automatic) as? Bool ?? true
        lastCheck = defaults.object(forKey: Keys.lastCheck) as? Date
        skippedVersion = defaults.string(forKey: Keys.skipped)
    }

    /// Reads the running app's version from its bundle (nil outside an .app).
    convenience init(source: UpdateSource = GitHubReleaseFeed(), defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        let isApp = bundle.bundleURL.pathExtension == "app"
        let version = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
        self.init(
            source: source,
            defaults: defaults,
            currentVersion: isApp ? version : nil,
            currentBuild: bundle.infoDictionary?["CFBundleVersion"] as? String,
            bundleURL: isApp ? bundle.bundleURL : nil,
            bundleID: bundle.bundleIdentifier
        )
    }

    var isAvailable: Bool { currentVersion != nil && bundleURL != nil }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    var availableUpdate: AvailableUpdate? {
        switch state {
        case .available(let update), .downloading(let update, _), .installing(let update), .manualInstall(let update, _): update
        default: nil
        }
    }

    // MARK: - Checking

    func isCheckDue(now: Date = Date()) -> Bool {
        guard isAvailable, automaticallyChecks else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= Self.checkInterval || lastCheck > now
    }

    /// Automatic check on launch (at most daily, a few seconds after launch, silent unless there's an update).
    func checkOnLaunchIfDue() {
        guard isCheckDue(), !Self.launchedWithDeveloperFlags else { return }
        work = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await self?.check(userInitiated: false)
        }
    }

    /// App menu › Check for Updates… and Settings › Check Now.
    func checkForUpdates() {
        guard !isBusy else {
            showSheet = true
            return
        }
        work?.cancel()
        work = Task { [weak self] in await self?.check(userInitiated: true) }
    }

    /// A user-initiated check always shows the sheet (also for "up to date" and errors); an automatic
    /// one only when a newer, non-skipped version exists.
    func check(userInitiated: Bool, now: Date = Date()) async {
        guard let currentVersion, isAvailable else {
            if userInitiated {
                state = .failed("Updates are only available in the installed app.")
                showSheet = true
            }
            return
        }
        guard !isBusy || state == .checking else { return }
        state = .checking
        if userInitiated { showSheet = true }
        do {
            let latest = try await source.latest()
            lastCheck = now
            defaults.set(now, forKey: Keys.lastCheck)
            if let latest, latest.version > currentVersion {
                state = .available(latest)
                if userInitiated || latest.version.description != skippedVersion { showSheet = true }
            } else {
                state = .upToDate
            }
        } catch is CancellationError {
            state = .idle
        } catch {
            state = .failed("Couldn’t check for updates: \(error.localizedDescription)")
        }
    }

    // MARK: - Choices

    func skipThisVersion() {
        if let update = availableUpdate {
            skippedVersion = update.version.description
            defaults.set(skippedVersion, forKey: Keys.skipped)
        }
        showSheet = false
    }

    func remindLater() {
        showSheet = false
    }

    func dismiss() {
        showSheet = false
        if case .failed = state { state = .idle }
    }

    func cancelDownload() {
        work?.cancel()
        work = nil
        if case .downloading(let update, _) = state { state = .available(update) }
    }

    func openReleasePage() {
        NSWorkspace.shared.open(availableUpdate?.pageURL ?? releasesPage)
    }

    // MARK: - Installing

    /// Downloads and verifies the update, then either swaps it in and relaunches, or (when the app
    /// can't replace itself) opens the DMG in Finder.
    func install() {
        guard let update = availableUpdate, let bundleURL, let bundleID, !isBusy else { return }
        work?.cancel()
        state = .downloading(update, fraction: 0)
        let installer = UpdateInstaller()
        work = Task { [weak self] in
            do {
                let dmg = try await installer.download(update) { fraction in
                    Task { @MainActor in self?.reportDownload(fraction) }
                }
                guard let self, !Task.isCancelled else { return }
                if let problem = UpdateInstaller.installProblem(for: bundleURL) {
                    self.state = .manualInstall(update, problem: problem)
                    NSWorkspace.shared.open(dmg)
                    return
                }
                self.state = .installing(update)
                let staged = try await installer.stage(from: dmg, replacing: bundleURL)
                do {
                    try await UpdateInstaller.validate(app: staged.app, bundleID: bundleID, version: update.version)
                    try Task.checkCancellation()
                } catch {
                    try? FileManager.default.removeItem(at: staged.directory)
                    throw error
                }
                installer.cleanUp()
                self.prepareForRelaunch()
                try UpdateInstaller.launchSwap(
                    waitingFor: ProcessInfo.processInfo.processIdentifier,
                    staged: staged,
                    target: bundleURL,
                    relaunch: self.relaunchAfterInstall
                )
                self.terminate()
            } catch is CancellationError {
                installer.cleanUp()
            } catch {
                installer.cleanUp()
                self?.state = .failed("Couldn’t install the update: \(error.localizedDescription)")
                self?.showSheet = true
            }
        }
    }

    private func reportDownload(_ fraction: Double) {
        if case .downloading(let update, _) = state { state = .downloading(update, fraction: fraction) }
    }

    /// Snapshot/analysis/dev runs must never pop an update sheet.
    static var launchedWithDeveloperFlags: Bool {
        ProcessInfo.processInfo.arguments.contains { argument in
            ["--snapshot", "--open=", "--analyze=", "--install-update", "--play"].contains { argument.hasPrefix($0) }
        }
    }
}
