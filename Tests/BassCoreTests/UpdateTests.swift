import Darwin
import Foundation
import Testing
@testable import BassCore

/// Builds small ad-hoc-signed app bundles and disk images for the updater tests.
enum FakeApp {
    static let bundleID = "io.github.samuel-fc.bassvisualiser.tests"

    static func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// An app bundle with a real (copied) executable, a marker resource and an ad-hoc signature.
    @discardableResult
    static func make(at url: URL, version: String, marker: String, bundleID: String = bundleID) throws -> URL {
        let fm = FileManager.default
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "1",
            "CFBundleExecutable": "Fake",
            "CFBundleName": "Fake",
            "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: contents.appendingPathComponent("MacOS/Fake"))
        try marker.write(to: contents.appendingPathComponent("Resources/marker.txt"), atomically: true, encoding: .utf8)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
        return url
    }

    static func marker(of app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8)
    }

    /// A compressed disk image containing `app` (like the release DMG).
    static func makeDMG(containing app: URL, at dmg: URL) throws {
        let source = dmg.deletingLastPathComponent().appendingPathComponent("dmg-src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        try FileManager.default.copyItem(at: app, to: source.appendingPathComponent(app.lastPathComponent))
        try run("/usr/bin/hdiutil", ["create", "-quiet", "-volname", "Fake", "-srcfolder", source.path, "-format", "UDZO", "-ov", dmg.path])
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.installFailed("\(tool) \(arguments.first ?? "") exited with \(process.terminationStatus)")
        }
    }
}

@Suite("Updates")
struct UpdateTests {
    // MARK: Versions

    @Test func versionParsingAndOrder() throws {
        let v = { (text: String) in try #require(AppVersion(text)) }
        #expect(try v("v0.2.0") == v("0.2.0"))
        #expect(try v("1.2") == v("1.2.0"))
        #expect(try v("1.2.0.0") == v("1.2.0"))
        #expect(try v("1.2.0+build.7") == v("1.2.0"))
        #expect(try v("0.10.0") > v("0.9.9"))
        #expect(try v("1.0.0") > v("1.0.0-beta.2"))
        #expect(try v("1.0.0-beta.10") > v("1.0.0-beta.2"))
        #expect(try v("1.0.0-beta") > v("1.0.0-alpha.9"))
        #expect(try v("1.0.0-alpha.1") > v("1.0.0-alpha"))
        #expect(try v("2.0.0") > v("1.99.99"))
        #expect(try v("v0.2.0").description == "0.2.0")
        for bad in ["", "v", "abc", "1..2", "1.2.x", "1.2.3-", "1.2.3.4.5", "-1.0"] {
            #expect(AppVersion(bad) == nil, "\(bad)")
        }
    }

    // MARK: Feed

    static func releaseJSON(tag: String = "v0.2.0", draft: Bool = false, prerelease: Bool = false, assets: [String]? = nil, body: String? = nil) -> Data {
        let names = assets ?? ["BassVisualiser-\(tag.dropFirst()).dmg", "BassVisualiser-\(tag.dropFirst()).dmg.sha256"]
        let assetJSON = names.map { name in
            #"{"name":"\#(name)","size":2997493,"browser_download_url":"https://github.com/Samuel-FC/bass-visualiser/releases/download/\#(tag)/\#(name)","content_type":"application/octet-stream"}"#
        }.joined(separator: ",")
        let notes = body ?? #"## What's new\r\n- Updates from inside the app\r\n\r\n<!-- install-notes -->\r\nThis build is not notarized.\r\n\r\n**Full Changelog**: https://github.com/x"#
        return Data(#"""
        {"tag_name":"\#(tag)","name":"Bass visualiser \#(tag.dropFirst())","html_url":"https://github.com/Samuel-FC/bass-visualiser/releases/tag/\#(tag)",
         "draft":\#(draft),"prerelease":\#(prerelease),"body":"\#(notes)","assets":[\#(assetJSON)]}
        """#.utf8)
    }

    @Test func parsesTheLatestRelease() throws {
        let update = try #require(try GitHubReleaseFeed.parse(Self.releaseJSON()))
        #expect(update.version == AppVersion("0.2.0"))
        #expect(update.title == "Bass visualiser 0.2.0")
        #expect(update.dmgURL.lastPathComponent == "BassVisualiser-0.2.0.dmg")
        #expect(update.checksumURL?.lastPathComponent == "BassVisualiser-0.2.0.dmg.sha256")
        #expect(update.size == 2_997_493)
        #expect(update.pageURL?.absoluteString == "https://github.com/Samuel-FC/bass-visualiser/releases/tag/v0.2.0")
        // Install instructions after the marker are for the web page only.
        #expect(update.notes == "## What's new\n- Updates from inside the app")
    }

    @Test func ignoresReleasesItCantInstall() throws {
        #expect(try GitHubReleaseFeed.parse(Self.releaseJSON(draft: true)) == nil)
        #expect(try GitHubReleaseFeed.parse(Self.releaseJSON(prerelease: true)) == nil)
        #expect(try GitHubReleaseFeed.parse(Self.releaseJSON(tag: "nightly")) == nil)
        #expect(try GitHubReleaseFeed.parse(Self.releaseJSON(assets: ["notes.txt"])) == nil)
        let noChecksum = try #require(try GitHubReleaseFeed.parse(Self.releaseJSON(assets: ["BassVisualiser-0.2.0.dmg"])))
        #expect(noChecksum.checksumURL == nil)
        #expect(throws: UpdateError.malformedFeed) { try GitHubReleaseFeed.parse(Data("{\"message\":\"Not Found\"}".utf8)) }
    }

    @Test func readsShasumOutput() {
        let line = "c92b0ffae918c8fcd88f9b648786df48ee9515f2139b0a81102c2bfde0a4bb0d  /Users/runner/work/bass-visualiser/bass-visualiser/dist/BassVisualiser-0.1.0.dmg\n"
        #expect(GitHubReleaseFeed.checksum(in: line) == "c92b0ffae918c8fcd88f9b648786df48ee9515f2139b0a81102c2bfde0a4bb0d")
        #expect(GitHubReleaseFeed.checksum(in: "nope") == nil)
        #expect(GitHubReleaseFeed.checksum(in: "") == nil)
    }

    // MARK: Install location

    @Test func detectsWhereTheAppCantReplaceItself() throws {
        let dir = try FakeApp.makeDirectory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("locked").path)
            try? FileManager.default.removeItem(at: dir)
        }
        let translocated = URL(fileURLWithPath: "/private/var/folders/ab/T/AppTranslocation/1234/d/Bass visualiser.app")
        #expect(UpdateInstaller.installProblem(for: translocated)?.contains("Applications") == true)

        let writable = try FakeApp.make(at: dir.appendingPathComponent("Bass visualiser.app"), version: "0.1.0", marker: "x")
        #expect(UpdateInstaller.installProblem(for: writable) == nil)

        let locked = dir.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let lockedApp = try FakeApp.make(at: locked.appendingPathComponent("Bass visualiser.app"), version: "0.1.0", marker: "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        #expect(UpdateInstaller.installProblem(for: lockedApp)?.contains("permission") == true)
    }

    // MARK: DMG → staged app → swap

    @Test func stagesAndValidatesTheAppFromADiskImage() async throws {
        let dir = try FakeApp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let built = try FakeApp.make(at: dir.appendingPathComponent("build/Bass visualiser.app"), version: "0.2.0", marker: "new")
        let dmg = dir.appendingPathComponent("BassVisualiser-0.2.0.dmg")
        try FakeApp.makeDMG(containing: built, at: dmg)

        let installed = dir.appendingPathComponent("Applications/Bass visualiser.app")
        try FakeApp.make(at: installed, version: "0.1.0", marker: "old")
        let installer = UpdateInstaller(workDirectory: dir.appendingPathComponent("work", isDirectory: true))
        let staged = try await installer.stage(from: dmg, replacing: installed)
        defer { try? FileManager.default.removeItem(at: staged.directory) }

        #expect(staged.directory.deletingLastPathComponent().standardizedFileURL.path == installed.deletingLastPathComponent().standardizedFileURL.path)
        #expect(staged.directory.lastPathComponent.hasPrefix(".bassvis-update-"))
        #expect(staged.app.lastPathComponent == "Bass visualiser.app")
        #expect(FakeApp.marker(of: staged.app) == "new")
        // The disk image was detached again.
        let mounts = (try? FileManager.default.contentsOfDirectory(atPath: installer.workDirectory.path)) ?? []
        #expect(mounts.isEmpty)

        try await UpdateInstaller.validate(app: staged.app, bundleID: FakeApp.bundleID, version: try #require(AppVersion("0.2.0")))
        await #expect(throws: UpdateError.invalidApp("expected version 0.3.0")) {
            try await UpdateInstaller.validate(app: staged.app, bundleID: FakeApp.bundleID, version: AppVersion("0.3.0")!)
        }
        await #expect(throws: UpdateError.invalidApp("unexpected bundle identifier")) {
            try await UpdateInstaller.validate(app: staged.app, bundleID: "com.example.other", version: AppVersion("0.2.0")!)
        }
        // A tampered bundle fails the signature check.
        try "evil".write(to: staged.app.appendingPathComponent("Contents/Resources/marker.txt"), atomically: true, encoding: .utf8)
        await #expect(throws: UpdateError.self) {
            try await UpdateInstaller.validate(app: staged.app, bundleID: FakeApp.bundleID, version: AppVersion("0.2.0")!)
        }
    }

    @Test func swapScriptReplacesTheAppAfterItQuits() async throws {
        let dir = try FakeApp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = try FakeApp.make(at: dir.appendingPathComponent("Bass visualiser.app"), version: "0.1.0", marker: "old")
        let stagingDir = dir.appendingPathComponent(".bassvis-update-test", isDirectory: true)
        let stagedApp = try FakeApp.make(at: stagingDir.appendingPathComponent("Bass visualiser.app"), version: "0.2.0", marker: "new")

        // Stands in for the running app: the swap must wait until it has exited.
        let app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["0.5"]
        try app.run()
        let started = Date()
        let child = try UpdateInstaller.launchSwap(
            waitingFor: app.processIdentifier,
            staged: UpdateInstaller.StagedApp(app: stagedApp, directory: stagingDir),
            target: target,
            relaunch: false
        )
        var status: Int32 = 0
        waitpid(child, &status, 0)

        #expect(Date().timeIntervalSince(started) >= 0.4, "swapped before the app quit")
        #expect(FakeApp.marker(of: target) == "new")
        #expect(!FileManager.default.fileExists(atPath: stagingDir.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(leftovers == ["Bass visualiser.app"])
    }

    // MARK: Real network (opt-in: BV_NETWORK_TESTS=1, needs the public repo)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BV_NETWORK_TESTS"] == "1"))
    func downloadsAndStagesTheRealLatestRelease() async throws {
        let update = try #require(try await GitHubReleaseFeed().latest())
        let dir = try FakeApp.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = UpdateInstaller(workDirectory: dir.appendingPathComponent("work", isDirectory: true))
        let fractions = Collector<Double>()
        let dmg = try await installer.download(update) { fractions.append($0) }
        #expect(fractions.values.last == 1)
        let installed = dir.appendingPathComponent("Applications/Bass visualiser.app")
        try FakeApp.make(at: installed, version: "0.0.1", marker: "old", bundleID: "io.github.samuel-fc.bassvisualiser")
        let staged = try await installer.stage(from: dmg, replacing: installed)
        try await UpdateInstaller.validate(app: staged.app, bundleID: "io.github.samuel-fc.bassvisualiser", version: update.version)
    }
}
