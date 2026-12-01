import Darwin
import Foundation

/// Downloads, verifies and stages a new version of the app, and hands the final swap to a small
/// detached shell script that runs after the app has quit.
///
/// Steps: download the DMG and its `.sha256` → verify → mount read-only → `ditto` the app into a hidden
/// staging folder next to the installed app (same volume, so the swap is a rename) → check bundle ID,
/// version and code signature → quit → the script swaps the bundles and relaunches.
public struct UpdateInstaller: Sendable {
    /// Temporary folder for the downloaded DMG and the mount point.
    public let workDirectory: URL

    public init(workDirectory: URL? = nil) {
        self.workDirectory = workDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("BassVisualiser-update-\(UUID().uuidString)", isDirectory: true)
    }

    /// Why the app at `bundle` can't be replaced in place (nil when it can). The caller then opens the
    /// DMG in Finder for a manual drag-to-Applications instead.
    public static func installProblem(for bundle: URL) -> String? {
        let path = bundle.standardizedFileURL.path
        if path.contains("/AppTranslocation/") {
            return "macOS is running Bass visualiser from a temporary, read-only location. Move it to your Applications folder, open it from there, and update again."
        }
        let parent = bundle.deletingLastPathComponent().path
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: parent), fm.isWritableFile(atPath: bundle.path) else {
            return "You don’t have permission to replace Bass visualiser in “\((parent as NSString).abbreviatingWithTildeInPath)”."
        }
        return nil
    }

    // MARK: - Download

    /// Downloads the DMG and verifies it against the release's SHA-256. `progress` reports 0…1.
    public func download(_ update: AvailableUpdate, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let checksumURL = update.checksumURL else { throw UpdateError.checksumMissing }
        let fm = FileManager.default
        try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        let (sumsData, sumsResponse) = try await URLSession.shared.data(from: checksumURL)
        try Self.check(sumsResponse)
        guard let expected = GitHubReleaseFeed.checksum(in: String(decoding: sumsData, as: UTF8.self)) else {
            throw UpdateError.checksumMissing
        }

        let delegate = DownloadProgressDelegate(expected: max(update.size, 1), progress: progress)
        let (downloaded, response) = try await URLSession.shared.download(from: update.dmgURL, delegate: delegate)
        try Self.check(response)
        let dmg = workDirectory.appendingPathComponent(update.dmgURL.lastPathComponent)
        if fm.fileExists(atPath: dmg.path) { try fm.removeItem(at: dmg) }
        try fm.moveItem(at: downloaded, to: dmg)
        guard try ModelStore.sha256(of: dmg) == expected else {
            try? fm.removeItem(at: dmg)
            throw UpdateError.checksumMismatch
        }
        progress(1)
        return dmg
    }

    // MARK: - Staging

    public struct StagedApp: Sendable {
        /// The new app bundle, named like the installed one.
        public var app: URL
        /// Hidden folder next to the installed app that holds `app` (removed by the swap script).
        public var directory: URL
    }

    /// Mounts `dmg` read-only and copies its app into a hidden folder next to `target`.
    public func stage(from dmg: URL, replacing target: URL) async throws -> StagedApp {
        let fm = FileManager.default
        let directory = target.deletingLastPathComponent()
            .appendingPathComponent(".bassvis-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let app = try await extractApp(from: dmg, to: directory.appendingPathComponent(target.lastPathComponent))
            return StagedApp(app: app, directory: directory)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    /// Mounts `dmg` (read-only, hidden from Finder) and `ditto`s the first `.app` on it to `destination`.
    public func extractApp(from dmg: URL, to destination: URL) async throws -> URL {
        let fm = FileManager.default
        let mountPoint = workDirectory.appendingPathComponent("mount-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let attach = try await ProcessRunner.run(
            Self.hdiutil,
            arguments: ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mountPoint.path]
        )
        guard attach.status == 0 else {
            try? fm.removeItem(at: mountPoint)
            throw UpdateError.mountFailed(attach.stderrTail.last ?? "hdiutil exit status \(attach.status)")
        }
        do {
            let apps = try fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
            guard let app = apps.first else { throw UpdateError.appMissing }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            let ditto = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: [app.path, destination.path])
            guard ditto.status == 0 else {
                throw UpdateError.installFailed(ditto.stderrTail.last ?? "ditto exit status \(ditto.status)")
            }
            await detach(mountPoint)
            return destination
        } catch {
            await detach(mountPoint)
            throw error
        }
    }

    private func detach(_ mountPoint: URL) async {
        _ = try? await ProcessRunner.run(Self.hdiutil, arguments: ["detach", mountPoint.path, "-force"])
        try? FileManager.default.removeItem(at: mountPoint)
    }

    /// Removes the downloaded DMG and mount folders.
    public func cleanUp() {
        try? FileManager.default.removeItem(at: workDirectory)
    }

    /// Checks that the staged app is ours, the expected version, and validly signed.
    public static func validate(app: URL, bundleID: String, version: AppVersion) async throws {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateError.invalidApp("no Info.plist") }
        guard info["CFBundleIdentifier"] as? String == bundleID else {
            throw UpdateError.invalidApp("unexpected bundle identifier")
        }
        guard let found = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), found == version else {
            throw UpdateError.invalidApp("expected version \(version)")
        }
        let codesign = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["--verify", "--deep", "--strict", app.path])
        guard codesign.status == 0 else {
            throw UpdateError.invalidApp("code signature: \(codesign.stderrTail.last ?? "invalid")")
        }
    }

    // MARK: - Swap

    /// Arguments: pid to wait for, staged app, installed app, relaunch (1/0), staging folder.
    /// Waits ≤ 60 s for the app to quit, renames the old bundle to a hidden backup, moves the new one
    /// into place (restoring the backup if that fails), cleans up and reopens the app.
    static let swapScript = #"""
    pid="$1"; new="$2"; target="$3"; relaunch="$4"; staging="$5"
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1))
      [ "$i" -gt 300 ] && exit 1
      sleep 0.2
    done
    backup="$(dirname "$target")/.$(basename "$target").old-$$"
    if [ -e "$target" ]; then
      mv "$target" "$backup" || exit 1
    fi
    if mv "$new" "$target"; then
      rm -rf "$backup"
    elif [ -e "$backup" ]; then
      mv "$backup" "$target"
    fi
    case "$(basename "$staging")" in
      .bassvis-update-*) rm -rf "$staging" ;;
    esac
    if [ "$relaunch" = "1" ]; then
      /usr/bin/open "$target"
    fi
    exit 0
    """#

    /// Starts the swap script in its own session (so it outlives the app) and returns its pid.
    @discardableResult
    public static func launchSwap(waitingFor pid: Int32, staged: StagedApp, target: URL, relaunch: Bool) throws -> pid_t {
        let arguments = ["/bin/sh", "-c", swapScript, "bassvis-update", String(pid), staged.app.path, target.path, relaunch ? "1" : "0", staged.directory.path]
        let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]

        var attributes = posix_spawnattr_t(bitPattern: 0)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var child: pid_t = 0
        let status = posix_spawn(&child, "/bin/sh", &actions, &attributes, argv, envp)
        guard status == 0 else {
            throw UpdateError.installFailed(String(cString: strerror(status)))
        }
        return child
    }

    // MARK: -

    static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")

    private static func check(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return }
        guard status == 200 else { throw UpdateError.downloadFailed(status) }
    }
}
