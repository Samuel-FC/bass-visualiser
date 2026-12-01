import Foundation
import Testing
@testable import BassCore
@testable import BassVisualiser

/// Returns a fixed answer instead of asking GitHub.
struct StubUpdateSource: UpdateSource {
    var result: Result<AvailableUpdate?, any Error>

    func latest() async throws -> AvailableUpdate? {
        try result.get()
    }
}

@MainActor
@Suite("Update controller", .serialized)
struct UpdateControllerTests {
    static func update(_ version: String) -> AvailableUpdate {
        AvailableUpdate(
            version: AppVersion(version)!,
            title: "Bass visualiser \(version)",
            notes: "- Something new",
            pageURL: nil,
            dmgURL: URL(string: "https://example.com/BassVisualiser-\(version).dmg")!,
            checksumURL: URL(string: "https://example.com/BassVisualiser-\(version).dmg.sha256")!,
            size: 1000
        )
    }

    func withController(
        installed: String? = "0.2.0",
        latest: Result<AvailableUpdate?, any Error>,
        _ body: @MainActor (UpdateController, UserDefaults) async throws -> Void
    ) async throws {
        let suiteName = "bassvis-update-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = UpdateController(
            source: StubUpdateSource(result: latest),
            defaults: defaults,
            currentVersion: installed.flatMap(AppVersion.init),
            bundleURL: installed == nil ? nil : URL(fileURLWithPath: "/Applications/Bass visualiser.app"),
            bundleID: "io.github.samuel-fc.bassvisualiser"
        )
        try await body(controller, defaults)
    }

    @Test func automaticCheckShowsANewerVersion() async throws {
        try await withController(latest: .success(Self.update("0.3.0"))) { updater, defaults in
            #expect(updater.isCheckDue())
            let now = Date()
            await updater.check(userInitiated: false, now: now)
            #expect(updater.state == .available(Self.update("0.3.0")))
            #expect(updater.showSheet)
            #expect(updater.lastCheck == now)
            #expect(defaults.object(forKey: UpdateController.Keys.lastCheck) as? Date == now)
            // Checked once today: not due again until tomorrow.
            #expect(!updater.isCheckDue(now: now.addingTimeInterval(3600)))
            #expect(updater.isCheckDue(now: now.addingTimeInterval(25 * 3600)))
        }
    }

    @Test func automaticCheckStaysQuietWhenUpToDateOrFailing() async throws {
        try await withController(latest: .success(Self.update("0.2.0"))) { updater, _ in
            await updater.check(userInitiated: false)
            #expect(updater.state == .upToDate)
            #expect(!updater.showSheet)
        }
        try await withController(latest: .success(nil)) { updater, _ in
            await updater.check(userInitiated: false)
            #expect(updater.state == .upToDate)
            #expect(!updater.showSheet)
        }
        try await withController(latest: .failure(UpdateError.feedUnavailable(503))) { updater, _ in
            await updater.check(userInitiated: false)
            #expect(!updater.showSheet)
            #expect(updater.lastCheck == nil, "a failed check is retried on the next launch")
            guard case .failed = updater.state else {
                Issue.record("expected .failed, got \(updater.state)")
                return
            }
        }
    }

    @Test func manualCheckAlwaysAnswers() async throws {
        try await withController(latest: .success(Self.update("0.1.0"))) { updater, _ in
            await updater.check(userInitiated: true)
            #expect(updater.state == .upToDate)
            #expect(updater.showSheet)
            updater.dismiss()
            #expect(!updater.showSheet)
        }
        try await withController(latest: .failure(UpdateError.feedUnavailable(500))) { updater, _ in
            await updater.check(userInitiated: true)
            #expect(updater.showSheet)
            guard case .failed(let message) = updater.state else {
                Issue.record("expected .failed, got \(updater.state)")
                return
            }
            #expect(message.contains("HTTP 500"))
        }
    }

    @Test func skippedVersionOnlyReturnsOnRequest() async throws {
        try await withController(latest: .success(Self.update("0.3.0"))) { updater, defaults in
            await updater.check(userInitiated: false)
            updater.skipThisVersion()
            #expect(!updater.showSheet)
            #expect(defaults.string(forKey: UpdateController.Keys.skipped) == "0.3.0")

            await updater.check(userInitiated: false)
            #expect(!updater.showSheet, "a skipped version doesn't pop up again")
            await updater.check(userInitiated: true)
            #expect(updater.showSheet, "but a manual check still offers it")
        }
    }

    @Test func settingsPersist() async throws {
        try await withController(latest: .success(nil)) { updater, defaults in
            #expect(updater.automaticallyChecks)
            updater.automaticallyChecks = false
            #expect(!updater.isCheckDue())
            let reopened = UpdateController(
                source: StubUpdateSource(result: .success(nil)),
                defaults: defaults,
                currentVersion: AppVersion("0.2.0"),
                bundleURL: URL(fileURLWithPath: "/Applications/Bass visualiser.app"),
                bundleID: "x"
            )
            #expect(!reopened.automaticallyChecks)
        }
    }

    @Test func disabledOutsideAnAppBundle() async throws {
        try await withController(installed: nil, latest: .success(Self.update("9.0.0"))) { updater, _ in
            #expect(!updater.isAvailable)
            #expect(!updater.isCheckDue())
            await updater.check(userInitiated: true)
            #expect(updater.state == .failed("Updates are only available in the installed app."))
            // The test runner isn't an .app either.
            #expect(UpdateController(defaults: UserDefaults(suiteName: "unused-\(UUID().uuidString)")!).isAvailable == false)
        }
    }
}
