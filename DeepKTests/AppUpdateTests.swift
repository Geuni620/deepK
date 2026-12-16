import AppKit
import Foundation

@main
@MainActor
struct AppUpdateTests {
    static func main() async throws {
        if CommandLine.arguments.contains("--live-check") {
            let release = try await AppReleaseClient().latestRelease()
            print("Live public release: \(release?.version.description ?? "none"); no app launched or installed")
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--probe-relaunch-termination"),
           CommandLine.arguments.count > idx + 2 {
            runRelaunchTerminationProbe(
                installedURL: URL(fileURLWithPath: CommandLine.arguments[idx + 1]),
                zipURL: URL(fileURLWithPath: CommandLine.arguments[idx + 2])
            )
            return
        }
        if CommandLine.arguments.contains("--probe-termination-failsafe") {
            runTerminationFailsafeProbe()
            return
        }
        try versionsAndShippingAssets()
        try await transport()
        try await launchPromptAndBackgroundChecks()
        try await failureRetryAndOptOut()
        try await deferredNoticeIsNotLost()
        await keepingCurrentVersionDoesNotRepeatWithinSession()
        await skippedVersionIsNotAnnouncedAgain()
        noticeDismissalAndPlacement()
        await singleFlightAndLateCancellation()
        try await installerEndToEndAndSecurityGuards()
        try await controllerInstallFlowAndCancellation()
        try await relaunchTerminationAndFailsafeE2E()
        print("App update checks passed: versions, assets, transport, launch prompt, skipped version, notice close/skip and placement, daily throttle, cache, opt-out, cancellation, secure in-app installer, and headless relaunch termination E2E")
    }

    private static func payload(
        tag: String = "v0.2.1",
        draft: Bool = false,
        prerelease: Bool = false,
        assets: Bool = true,
        externalAsset: Bool = false,
        includeChecksumAsset: Bool = true,
        digest: String? = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    ) throws -> Data {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let stem = "deepK-distribution-\(version)-arm64-abc123456789"
        let name = "\(stem).zip"
        let checksumName = "\(stem).sha256"
        var assetList: [[String: Any]] = []
        if assets {
            var zipEntry: [String: Any] = [
                "name": name,
                "browser_download_url": externalAsset
                    ? "https://example.invalid/app.zip"
                    : "https://github.com/Geuni620/deepK/releases/download/\(tag)/\(name)",
                "size": 14_000_000,
            ]
            if let digest { zipEntry["digest"] = digest }
            assetList.append(zipEntry)
            if includeChecksumAsset {
                assetList.append([
                    "name": checksumName,
                    "browser_download_url": "https://github.com/Geuni620/deepK/releases/download/\(tag)/\(checksumName)",
                    "size": 114,
                ])
            }
        }
        return try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease,
            "html_url": "https://example.invalid/do-not-open-this",
            "assets": assetList,
        ])
    }

    private static func versionsAndShippingAssets() throws {
        precondition(AppVersion("0.9.9")! < AppVersion("0.10.0")!)
        precondition(AppVersion("v0.2.1") == AppVersion("0.2.1"))
        precondition(AppVersion("1.0.0")! > AppVersion("0.99.99")!)
        for invalid in ["", "0.2", "0.2.1.0", "01.2.0", "0.2.-1", "0.2.1-beta", "0.2.1+meta", " 0.2.1", "0.2.١", "999999999999999999999999.0.0"] {
            precondition(AppVersion(invalid) == nil, "reject unsupported version: \(invalid)")
        }
        let release = try AppReleaseClient.decode(payload())!
        precondition(release.pageURL.absoluteString == "https://github.com/Geuni620/deepK/releases/tag/v0.2.1",
                     "the response cannot choose an external update page")
        precondition(release.asset?.name == "deepK-distribution-0.2.1-arm64-abc123456789.zip")
        precondition(release.asset?.checksumURL?.lastPathComponent == "deepK-distribution-0.2.1-arm64-abc123456789.sha256")
        precondition(release.asset?.expectedSHA256 == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")

        precondition(AppReleaseClient.isAllowedDownloadURL(URL(string: "https://github.com/Geuni620/deepK/releases/download/v0.5.0/app.zip")!))
        precondition(AppReleaseClient.isAllowedDownloadURL(URL(string: "https://objects.githubusercontent.com/some/path")!))
        precondition(!AppReleaseClient.isAllowedDownloadURL(URL(string: "http://github.com/Geuni620/deepK/app.zip")!))
        precondition(!AppReleaseClient.isAllowedDownloadURL(URL(string: "https://evil.example/app.zip")!))

        let hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        precondition(AppReleaseClient.parseSHA256File("\(hash)  deepK-distribution-0.5.0-arm64-abc.zip\n",
                                                      expectedFileName: "deepK-distribution-0.5.0-arm64-abc.zip") == hash)
        precondition(AppReleaseClient.parseSHA256File("\(hash.uppercased()) *deepK-distribution-0.5.0-arm64-abc.zip",
                                                      expectedFileName: "deepK-distribution-0.5.0-arm64-abc.zip") == hash)
        precondition(AppReleaseClient.parseSHA256File("\(hash)  other.zip",
                                                      expectedFileName: "deepK-distribution-0.5.0-arm64-abc.zip") == nil)
        precondition(AppReleaseClient.parseSHA256File("notahash  deepK-distribution-0.5.0-arm64-abc.zip",
                                                      expectedFileName: "deepK-distribution-0.5.0-arm64-abc.zip") == nil)

        let draft = try AppReleaseClient.decode(payload(draft: true))
        let prerelease = try AppReleaseClient.decode(payload(prerelease: true))
        let sourceOnly = try AppReleaseClient.decode(payload(assets: false))
        let externalAsset = try AppReleaseClient.decode(payload(externalAsset: true))
        precondition(draft == nil && prerelease == nil)
        precondition(sourceOnly == nil, "source-only releases are not installable updates")
        precondition(externalAsset == nil)
        do {
            _ = try AppReleaseClient.decode(Data("{}".utf8))
            preconditionFailure("incomplete responses must fail")
        } catch AppReleaseClient.Failure.invalidRelease {}
        do {
            _ = try AppReleaseClient.decode(Data(repeating: 32, count: 1_048_577))
            preconditionFailure("oversized responses must fail")
        } catch AppReleaseClient.Failure.invalidRelease {}
    }

    private static func transport() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = AppReleaseClient(session: session)
        UpdateURLProtocol.stub.set(status: 200, data: try payload())
        let release = try await client.latestRelease()
        precondition(release?.version == AppVersion("0.2.1"))
        let request = UpdateURLProtocol.stub.lastRequest!
        precondition(request.url == AppReleaseClient.endpoint && request.url?.query == nil)
        precondition(request.httpBody == nil && request.httpMethod == "GET")
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "User-Agent") == "deepK-update-checker")
        precondition(request.cachePolicy == .reloadIgnoringLocalCacheData && request.timeoutInterval == 10)
        UpdateURLProtocol.stub.set(status: 404, data: Data())
        let missing = try await client.latestRelease()
        precondition(missing == nil)
        for status in [403, 429, 500] {
            UpdateURLProtocol.stub.set(status: status, data: Data())
            do {
                _ = try await client.latestRelease()
                preconditionFailure("HTTP failures must not become up-to-date results")
            } catch let error as AppReleaseClient.Failure {
                precondition(error == (status == 500 ? .response : .rateLimited))
            }
        }
    }

    private static func launchPromptAndBackgroundChecks() async throws {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = UpdateClock()
        let fetcher = UpdateFetcher(release: AppRelease(tag: "v0.2.1")!)
        let controller = makeController(defaults, clock: clock, fetcher: fetcher)
        var notices = 0
        controller.onUpdateAvailable = { _ in notices += 1; return true }

        // First launch checks immediately and asks the user whether to update.
        let launchCheck = await controller.check(trigger: .launch)
        precondition(launchCheck == .checked && controller.availableRelease?.version == AppVersion("0.2.1"))
        precondition(notices == 1 && !controller.isChecking)

        // Subsequent background check within 24h is throttled and does not nag again in the same session.
        let backgroundCheck = await controller.check(trigger: .background)
        let countAfterBg = await fetcher.count
        precondition(backgroundCheck == .skipped && countAfterBg == 1 && notices == 1)

        // Relaunching the app checks right away and prompts again if still outdated.
        let reopened = makeController(defaults, clock: clock, fetcher: fetcher)
        reopened.onUpdateAvailable = { _ in notices += 1; return true }
        precondition(reopened.availableRelease != nil, "a known update must survive a restart")
        let reopenedLaunch = await reopened.check(trigger: .launch)
        let countAfterRelaunch = await fetcher.count
        precondition(reopenedLaunch == .checked && countAfterRelaunch == 2 && notices == 2,
                     "launching the app should check and ask whether to update")

        // Offline launch still asks once using the cached newer release.
        let offlineReopened = makeController(defaults, clock: clock, fetcher: fetcher)
        offlineReopened.onUpdateAvailable = { _ in notices += 1; return true }
        await fetcher.set(failing: true)
        let offlineLaunch = await offlineReopened.check(trigger: .launch)
        precondition(offlineLaunch == .failed && notices == 3,
                     "offline launch should still notify about a cached available update")
        await fetcher.set(failing: false)

        // A newer release arriving after 24h notifies again in the running session.
        clock.date.addTimeInterval(86_401)
        await fetcher.set(release: AppRelease(tag: "v0.2.2")!)
        let next = await reopened.check(trigger: .background)
        precondition(next == .checked && notices == 4)
        let manual = await reopened.check(manual: true)
        precondition(manual == .checked && notices == 4, "manual checks let the caller present the result")

        // Once the new version is installed, no old update badge or prompt remains.
        let installedNewVersion = AppUpdateController(currentVersion: "0.2.2", defaults: defaults,
            automaticallyChecksByDefault: true, now: { clock.date }, fetch: { try await fetcher.next() })
        precondition(installedNewVersion.availableRelease == nil, "installed versions must not retain an old update badge")
        let installedCheck = await installedNewVersion.check(trigger: .launch)
        precondition(installedCheck == .checked && installedNewVersion.availableRelease == nil,
                     "a fresh check must not offer the already installed version")
    }

    private static func failureRetryAndOptOut() async throws {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = UpdateClock()
        let fetcher = UpdateFetcher(release: AppRelease(tag: "v0.2.1")!)
        let controller = makeController(defaults, clock: clock, fetcher: fetcher)
        _ = await controller.check(trigger: .launch)
        await fetcher.set(failing: true)
        let failed = await controller.check(manual: true)
        precondition(failed == .failed && controller.availableRelease != nil, "network failure must not erase a known update")
        clock.date.addTimeInterval(3_599)
        let early = await controller.check(trigger: .background)
        precondition(early == .skipped)
        clock.date.addTimeInterval(2)
        let retry = await controller.check(trigger: .background)
        precondition(retry == .failed, "failed automatic checks retry after an hour")
        controller.setAutomaticallyChecks(false)
        let before = await fetcher.count
        clock.date.addTimeInterval(86_401)
        let disabledLaunch = await controller.check(trigger: .launch)
        let disabledBg = await controller.check(trigger: .background)
        let after = await fetcher.count
        precondition(disabledLaunch == .skipped && disabledBg == .skipped && after == before)
        await fetcher.set(failing: false)
        let manual = await controller.check(manual: true)
        precondition(manual == .checked, "opting out of automatic checks keeps manual checks usable")

        let reopened = makeController(defaults, clock: clock, fetcher: fetcher)
        precondition(!reopened.automaticallyChecks, "the preference persists")
        let older = AppUpdateController(currentVersion: "0.3.0", defaults: defaults,
            automaticallyChecksByDefault: false, now: { clock.date }, fetch: { try await fetcher.next() })
        let result = await older.check(manual: true)
        precondition(result == .checked && older.availableRelease == nil, "never offer a downgrade")
    }

    private static func deferredNoticeIsNotLost() async throws {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = UpdateClock()
        let fetcher = UpdateFetcher(release: AppRelease(tag: "v0.2.1")!)
        let controller = makeController(defaults, clock: clock, fetcher: fetcher)
        var canPresent = false
        var shown = 0
        controller.onUpdateAvailable = { _ in
            guard canPresent else { return false }
            shown += 1
            return true
        }
        _ = await controller.check(trigger: .launch)
        precondition(shown == 0)
        canPresent = true
        let result = await controller.check(trigger: .background)
        let count = await fetcher.count
        precondition(result == .skipped && shown == 1 && count == 1,
                     "deferred UI can present the cached update without another network request")
    }

    private static func singleFlightAndLateCancellation() async {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = UpdateGate()
        let controller = AppUpdateController(currentVersion: "0.2.0", defaults: defaults,
            automaticallyChecksByDefault: true, fetch: { await gate.fetch() })
        var shown = 0
        controller.onUpdateAvailable = { _ in shown += 1; return true }
        let pending = Task { await controller.check(trigger: .launch) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await gate.isWaiting) {
            precondition(ContinuousClock.now < deadline, "the request must start")
            await Task.yield()
        }
        let duplicate = await controller.check(manual: true)
        precondition(duplicate == .skipped && controller.isChecking)
        controller.stop()
        await gate.finish(AppRelease(tag: "v0.9.0")!)
        let result = await pending.value
        precondition(result == .cancelled && controller.availableRelease == nil && !controller.isChecking && shown == 0,
                     "a late response after shutdown cannot notify or update the cache")
        precondition(defaults.object(forKey: "updateLastAttempt") == nil)
    }

    private static func keepingCurrentVersionDoesNotRepeatWithinSession() async {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = UpdateClock()
        let fetcher = UpdateFetcher(release: AppRelease(tag: "v0.2.1")!)
        let controller = makeController(defaults, clock: clock, fetcher: fetcher)
        var notices = 0
        controller.onUpdateAvailable = { _ in notices += 1; return true }
        _ = await controller.check(trigger: .launch)
        // Within the same running session, daily background checks must not nag repeatedly for the same version.
        clock.date.addTimeInterval(86_401)
        let sameRelease = await controller.check(trigger: .background)
        precondition(sameRelease == .checked && notices == 1,
                     "keeping the current version must not repeat the same notice within one running session")
        precondition(controller.currentVersion == AppVersion("0.2.0") && controller.automaticallyChecks)
        precondition(controller.availableRelease?.version == AppVersion("0.2.1"),
                     "the update remains accessible from the menu when the user wants it")

        // A newer release arriving while running still announces immediately.
        await fetcher.set(release: AppRelease(tag: "v0.2.2")!)
        clock.date.addTimeInterval(86_401)
        let newer = await controller.check(trigger: .background)
        precondition(newer == .checked && notices == 2,
                     "a later release can still be announced after declining an earlier one")
    }

    private static func skippedVersionIsNotAnnouncedAgain() async {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = UpdateClock()
        let fetcher = UpdateFetcher(release: AppRelease(tag: "v0.2.1")!)
        let controller = makeController(defaults, clock: clock, fetcher: fetcher)
        var notices = 0
        controller.onUpdateAvailable = { _ in notices += 1; return true }
        _ = await controller.check(trigger: .launch)
        precondition(notices == 1)

        // Skipping a release the user was not offered is ignored.
        controller.skip(AppRelease(tag: "v0.2.5")!)
        precondition(defaults.string(forKey: "updateSkippedVersion") == nil)

        controller.skip(controller.availableRelease!)
        precondition(controller.availableRelease?.version == AppVersion("0.2.1")
                     && defaults.string(forKey: "updateAvailableTag") == "v0.2.1",
                     "skipping keeps the release offered from the menu in the running app")

        // Relaunching, online or offline, no longer announces the skipped version.
        let reopened = makeController(defaults, clock: clock, fetcher: fetcher)
        reopened.onUpdateAvailable = { _ in notices += 1; return true }
        let relaunch = await reopened.check(trigger: .launch)
        precondition(relaunch == .checked && notices == 1, "a skipped version must not be announced on launch")
        let offline = makeController(defaults, clock: clock, fetcher: fetcher)
        offline.onUpdateAvailable = { _ in notices += 1; return true }
        precondition(offline.availableRelease?.version == AppVersion("0.2.1"),
                     "a skipped release is still offered from the menu when reopened offline")
        await fetcher.set(failing: true)
        let offlineLaunch = await offline.check(trigger: .launch)
        precondition(offlineLaunch == .failed && notices == 1, "a cached skipped version must not be announced either")
        await fetcher.set(failing: false)
        clock.date.addTimeInterval(86_401)
        let background = await reopened.check(trigger: .background)
        precondition(background == .checked && notices == 1, "daily checks must not announce a skipped version")

        // The skipped version stays available from the menu and from a manual check.
        precondition(reopened.availableRelease?.version == AppVersion("0.2.1"))
        let manual = await reopened.check(manual: true)
        precondition(manual == .checked && reopened.availableRelease?.version == AppVersion("0.2.1"))

        // A newer release is announced again.
        await fetcher.set(release: AppRelease(tag: "v0.2.2")!)
        clock.date.addTimeInterval(86_401)
        let newer = await reopened.check(trigger: .background)
        precondition(newer == .checked && notices == 2, "a release newer than the skipped one must be announced")
    }

    private static func noticeDismissalAndPlacement() {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("v0.2.1", forKey: "updateAvailableTag")
        let controller = AppUpdateController(currentVersion: "0.2.0", defaults: defaults,
            automaticallyChecksByDefault: true, fetch: { nil })
        let release = controller.availableRelease!

        // Closing (X, ⌘W, Esc, or Close after a failure) only hides the notice for this run.
        AppUpdateNotice.apply(.closeForNow, release: release, updates: controller)
        precondition(defaults.string(forKey: "updateSkippedVersion") == nil, "closing must not decline the version")
        // Only Skip declines it for good.
        AppUpdateNotice.apply(.skip, release: release, updates: controller)
        precondition(defaults.string(forKey: "updateSkippedVersion") == "0.2.1", "Skip must decline the version")

        // The notice follows the status item only while it is in a screen's menu bar band.
        let screens = [CGRect(x: 0, y: 0, width: 3008, height: 1692), CGRect(x: -1512, y: 710, width: 1512, height: 982)]
        let menuBarItem = CGRect(x: 2900, y: 1662, width: 30, height: 30)
        precondition(AppUpdateNotice.menuBarAnchor(menuBarItem, screenFrames: screens) == menuBarItem)
        let secondScreenItem = CGRect(x: -100, y: 1660, width: 24, height: 24)
        precondition(AppUpdateNotice.menuBarAnchor(secondScreenItem, screenFrames: screens) == secondScreenItem)
        // Seen right after launch: a frame low on the screen placed the notice in the lower corner.
        precondition(AppUpdateNotice.menuBarAnchor(CGRect(x: 2900, y: 190, width: 30, height: 22), screenFrames: screens) == nil)
        precondition(AppUpdateNotice.menuBarAnchor(.zero, screenFrames: screens) == nil)
        precondition(AppUpdateNotice.menuBarAnchor(nil, screenFrames: screens) == nil)
        precondition(AppUpdateNotice.menuBarAnchor(CGRect(x: 5000, y: 5000, width: 30, height: 30), screenFrames: screens) == nil)

        // Window closing is blocked only during verification/bundle swap, never while relaunching.
        precondition(AppUpdateNotice.allowsWindowClose(for: .idle))
        precondition(AppUpdateNotice.allowsWindowClose(for: .checking))
        precondition(AppUpdateNotice.allowsWindowClose(for: .downloading(progress: 0.5)))
        precondition(!AppUpdateNotice.allowsWindowClose(for: .verifying))
        precondition(!AppUpdateNotice.allowsWindowClose(for: .installing))
        precondition(AppUpdateNotice.allowsWindowClose(for: .relaunching))
        precondition(AppUpdateNotice.allowsWindowClose(for: .failed("error")))
    }

    private static func installerEndToEndAndSecurityGuards() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("deepk-installer-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // Eligibility checks
        let devTarget = AppUpdateInstallTarget(
            bundleURL: tempRoot.appendingPathComponent("deepK Dev.app"),
            bundleIdentifier: "com.deepk.app.dev",
            currentVersion: AppVersion("0.4.0")!,
            expectedTeamIdentifier: "TEAM123456"
        )
        do {
            try AppUpdateInstaller.validateInstallEligibility(target: devTarget)
            preconditionFailure("dev builds must not self-update")
        } catch AppUpdateInstallError.devBuildUnsupported {}

        let translocatedTarget = AppUpdateInstallTarget(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/1234/d/deepK.app"),
            bundleIdentifier: "com.deepk.app",
            currentVersion: AppVersion("0.4.0")!,
            expectedTeamIdentifier: "TEAM123456"
        )
        do {
            try AppUpdateInstaller.validateInstallEligibility(target: translocatedTarget)
            preconditionFailure("translocated bundles must be rejected")
        } catch AppUpdateInstallError.readOnlyLocation {}

        // Build an existing 0.4.0 app and a staged 0.5.0 zip on disk.
        let installedApp = tempRoot.appendingPathComponent("deepK.app", isDirectory: true)
        try createMockApp(at: installedApp, bundleID: "com.deepk.app", version: "0.4.0", minMacOS: "15.0")

        let zipDir = tempRoot.appendingPathComponent("pack-0.5.0", isDirectory: true)
        let newApp = zipDir.appendingPathComponent("deepK.app", isDirectory: true)
        try createMockApp(at: newApp, bundleID: "com.deepk.app", version: "0.5.0", minMacOS: "15.0")
        let zipName = "deepK-distribution-0.5.0-arm64-abc123456789.zip"
        let sourceZip = tempRoot.appendingPathComponent(zipName)
        try packZIP(appURL: newApp, to: sourceZip)
        let validHash = try AppUpdateInstaller.sha256Hex(of: sourceZip)

        let target = AppUpdateInstallTarget(
            bundleURL: installedApp,
            bundleIdentifier: "com.deepk.app",
            currentVersion: AppVersion("0.4.0")!,
            expectedTeamIdentifier: "TEAM123456"
        )
        let downloadURL = URL(string: "https://github.com/Geuni620/deepK/releases/download/v0.5.0/\(zipName)")!
        let checksumURL = URL(string: "https://github.com/Geuni620/deepK/releases/download/v0.5.0/deepK-distribution-0.5.0-arm64-abc123456789.sha256")!

        // 1. Checksum mismatch must abort and preserve installed 0.4.0 app.
        let badHashRelease = AppRelease(tag: "v0.5.0", asset: AppReleaseAsset(
            name: zipName,
            downloadURL: downloadURL,
            checksumURL: checksumURL,
            expectedSHA256: validHash,
            size: 1024
        ))!
        let mismatchInstaller = AppUpdateInstaller(
            downloadZIP: { _, _, progress in
                progress(0.5)
                let copy = tempRoot.appendingPathComponent("dl-mismatch-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: sourceZip, to: copy)
                return copy
            },
            fetchChecksum: { _ in "0000000000000000000000000000000000000000000000000000000000000000  \(zipName)\n" },
            verifySignature: { _, _ in },
            scheduleRelaunch: { _, _ in preconditionFailure("must not relaunch on mismatch") }
        )
        do {
            try await mismatchInstaller.install(release: badHashRelease, target: target, onState: { _ in })
            preconditionFailure("checksum mismatch must fail")
        } catch AppUpdateInstallError.checksumMismatch {}
        precondition(readVersion(of: installedApp) == "0.4.0", "failed update must leave installed app untouched")

        // 2. Signature verification failure must abort and preserve installed 0.4.0 app.
        let badSigInstaller = AppUpdateInstaller(
            downloadZIP: { _, _, _ in
                let copy = tempRoot.appendingPathComponent("dl-badsig-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: sourceZip, to: copy)
                return copy
            },
            fetchChecksum: { _ in "\(validHash)  \(zipName)\n" },
            verifySignature: { _, _ in throw AppUpdateInstallError.signatureVerificationFailed },
            scheduleRelaunch: { _, _ in preconditionFailure("must not relaunch on bad signature") }
        )
        do {
            try await badSigInstaller.install(release: badHashRelease, target: target, onState: { _ in })
            preconditionFailure("signature failure must block install")
        } catch AppUpdateInstallError.signatureVerificationFailed {}
        precondition(readVersion(of: installedApp) == "0.4.0")

        // 3. Escaping symlink inside extracted bundle must be rejected.
        let evilExtract = tempRoot.appendingPathComponent("evil-extract", isDirectory: true)
        let evilApp = evilExtract.appendingPathComponent("deepK.app", isDirectory: true)
        try createMockApp(at: evilApp, bundleID: "com.deepk.app", version: "0.5.0", minMacOS: "15.0")
        try fm.createSymbolicLink(at: evilApp.appendingPathComponent("Contents/Resources/escape"),
                                  withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        do {
            _ = try AppUpdateInstaller.locateAndValidateExtractedApp(
                in: evilExtract, expectedVersion: AppVersion("0.5.0")!, target: target)
            preconditionFailure("escaping symlink must be rejected")
        } catch AppUpdateInstallError.invalidAppBundle {}

        // 4. Unsupported macOS minimum version must be rejected.
        let futureExtract = tempRoot.appendingPathComponent("future-extract", isDirectory: true)
        try createMockApp(at: futureExtract.appendingPathComponent("deepK.app"), bundleID: "com.deepk.app", version: "0.5.0", minMacOS: "99.0")
        do {
            _ = try AppUpdateInstaller.locateAndValidateExtractedApp(
                in: futureExtract, expectedVersion: AppVersion("0.5.0")!, target: target)
            preconditionFailure("unsupported macOS version must be rejected")
        } catch AppUpdateInstallError.unsupportedMacOS("99.0") {}

        // 5. Full end-to-end atomic swap and relaunch scheduling succeeds!
        let stateRecorder = StateRecorder()
        let relaunchRecorder = RelaunchRecorder()
        let validInstaller = AppUpdateInstaller(
            downloadZIP: { _, _, progress in
                progress(0.5)
                let copy = tempRoot.appendingPathComponent("dl-ok-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: sourceZip, to: copy)
                return copy
            },
            fetchChecksum: { _ in "\(validHash)  \(zipName)\n" },
            verifySignature: { _, _ in },
            scheduleRelaunch: { url, pid in relaunchRecorder.record(url: url, pid: pid) }
        )
        try await validInstaller.install(release: badHashRelease, target: target) { state in
            stateRecorder.record(state)
        }
        precondition(readVersion(of: installedApp) == "0.5.0", "atomic replace must update the app bundle to 0.5.0")
        let recordedStates = stateRecorder.states
        precondition(recordedStates.contains(.verifying) && recordedStates.contains(.installing) && recordedStates.contains(.relaunching))
        precondition(relaunchRecorder.url?.standardizedFileURL == installedApp.standardizedFileURL)
    }

    private static func controllerInstallFlowAndCancellation() async throws {
        let suite = "com.deepk.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("deepk-ctrl-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let installedApp = tempRoot.appendingPathComponent("deepK.app", isDirectory: true)
        try createMockApp(at: installedApp, bundleID: "com.deepk.app", version: "0.4.0", minMacOS: "15.0")
        let zipName = "deepK-distribution-0.5.0-arm64-abc123456789.zip"
        let sourceZip = tempRoot.appendingPathComponent(zipName)
        let packApp = tempRoot.appendingPathComponent("pack/deepK.app", isDirectory: true)
        try createMockApp(at: packApp, bundleID: "com.deepk.app", version: "0.5.0", minMacOS: "15.0")
        try packZIP(appURL: packApp, to: sourceZip)
        let hash = try AppUpdateInstaller.sha256Hex(of: sourceZip)

        let release = AppRelease(tag: "v0.5.0", asset: AppReleaseAsset(
            name: zipName,
            downloadURL: URL(string: "https://github.com/Geuni620/deepK/releases/download/v0.5.0/\(zipName)")!,
            checksumURL: nil,
            expectedSHA256: hash,
            size: 1024
        ))!

        // Test cancellation during download
        let downloadGate = DownloadGate()
        let cancelInstaller = AppUpdateInstaller(
            downloadZIP: { _, _, progress in
                progress(0.25)
                try await downloadGate.waitUntilCancelled()
                preconditionFailure("should cancel")
            },
            verifySignature: { _, _ in },
            scheduleRelaunch: { _, _ in }
        )
        let cancelController = AppUpdateController(
            currentVersion: "0.4.0",
            defaults: defaults,
            automaticallyChecksByDefault: true,
            fetch: { release },
            installer: cancelInstaller,
            installTargetProvider: { current in
                AppUpdateInstallTarget(bundleURL: installedApp, bundleIdentifier: "com.deepk.app",
                                       currentVersion: current, expectedTeamIdentifier: "TEAM123456")
            }
        )
        _ = await cancelController.check(trigger: .launch)
        cancelController.installAvailableUpdate()
        let waitDeadline = ContinuousClock.now + .seconds(3)
        while !(await downloadGate.started) {
            precondition(ContinuousClock.now < waitDeadline, "download must start")
            await Task.yield()
        }
        precondition(cancelController.installState.canCancel)
        cancelController.cancelInstall()
        precondition(cancelController.installState == .idle && !cancelController.isInstalling)

        // Test full install via controller triggers terminate callback
        var terminated = false
        let okInstaller = AppUpdateInstaller(
            downloadZIP: { _, _, progress in
                progress(1.0)
                let copy = tempRoot.appendingPathComponent("dl-ctrl-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: sourceZip, to: copy)
                return copy
            },
            verifySignature: { _, _ in },
            scheduleRelaunch: { _, _ in }
        )
        let okController = AppUpdateController(
            currentVersion: "0.4.0",
            defaults: defaults,
            automaticallyChecksByDefault: true,
            fetch: { release },
            installer: okInstaller,
            installTargetProvider: { current in
                AppUpdateInstallTarget(bundleURL: installedApp, bundleIdentifier: "com.deepk.app",
                                       currentVersion: current, expectedTeamIdentifier: "TEAM123456")
            }
        )
        okController.onTerminateForRelaunch = { terminated = true }
        _ = await okController.check(trigger: .launch)
        okController.installAvailableUpdate()
        let finishDeadline = ContinuousClock.now + .seconds(5)
        while !terminated {
            precondition(ContinuousClock.now < finishDeadline, "controller must finish install and trigger relaunch terminate")
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(okController.installState == .relaunching)
        precondition(readVersion(of: installedApp) == "0.5.0")
    }

    private static func relaunchTerminationAndFailsafeE2E() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("deepk-relaunch-e2e-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let installedApp = tempRoot.appendingPathComponent("deepK.app", isDirectory: true)
        try createMockApp(at: installedApp, bundleID: "com.deepk.app", version: "0.6.1", minMacOS: "15.0")

        let markerURL = tempRoot.appendingPathComponent("relaunched-0.6.2.txt")
        let packApp = tempRoot.appendingPathComponent("pack/deepK.app", isDirectory: true)
        try createMockApp(at: packApp, bundleID: "com.deepk.app", version: "0.6.2", minMacOS: "15.0")
        let markerScript = "#!/bin/sh\necho launched > \"\(markerURL.path)\"\nexit 0\n"
        let execURL = packApp.appendingPathComponent("Contents/MacOS/deepK")
        try Data(markerScript.utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let zipURL = tempRoot.appendingPathComponent("deepK-distribution-0.6.2-arm64-abc123456789.zip")
        try packZIP(appURL: packApp, to: zipURL)

        let selfExecutable = URL(fileURLWithPath: CommandLine.arguments[0])

        // 1) Full headless AppKit install + deferred termination + real defaultScheduleRelaunch
        let relaunchExit = try await runChildProcess(
            executableURL: selfExecutable,
            arguments: ["--probe-relaunch-termination", installedApp.path, zipURL.path],
            timeout: .seconds(10)
        )
        precondition(relaunchExit == 0, "headless relaunch termination probe must exit cleanly (got \(relaunchExit))")
        precondition(readVersion(of: installedApp) == "0.6.2", "relaunch probe must atomically replace bundle to 0.6.2")

        let markerDeadline = ContinuousClock.now + .seconds(5)
        while !fm.fileExists(atPath: markerURL.path) && ContinuousClock.now < markerDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(fm.fileExists(atPath: markerURL.path), "defaultScheduleRelaunch must launch the replaced 0.6.2 app after exit")

        // 2) Failsafe timer must still fire inside NSModalPanelRunLoopMode even if dispatch_main_queue is blocked
        let failsafeExit = try await runChildProcess(
            executableURL: selfExecutable,
            arguments: ["--probe-termination-failsafe"],
            timeout: .seconds(5)
        )
        precondition(failsafeExit == 0, "RunLoop.main termination failsafe probe must exit cleanly (got \(failsafeExit))")
    }

    private static func runChildProcess(
        executableURL: URL,
        arguments: [String],
        timeout: Duration
    ) async throws -> Int32 {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let deadline = ContinuousClock.now + timeout
        while process.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        if process.isRunning {
            process.terminate()
            try? await Task.sleep(for: .milliseconds(100))
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            preconditionFailure("child probe \(arguments) timed out")
        }
        return process.terminationStatus
    }

    private static func runRelaunchTerminationProbe(installedURL: URL, zipURL: URL) {
        let app = NSApplication.shared
        let delegate = RelaunchTerminationProbeDelegate(installedURL: installedURL, zipURL: zipURL)
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func runTerminationFailsafeProbe() {
        let app = NSApplication.shared
        let delegate = TerminationFailsafeProbeDelegate()
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func createMockApp(at appURL: URL, bundleID: String, version: String, minMacOS: String) throws {
        let fm = FileManager.default
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resourcesDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "100",
            "CFBundleExecutable": "deepK",
            "LSMinimumSystemVersion": minMacOS,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: appURL.appendingPathComponent("Contents/Info.plist"))
        let execURL = macOSDir.appendingPathComponent("deepK")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
    }

    private static func packZIP(appURL: URL, to zipURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, zipURL.path]
        try process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0, "ditto pack must succeed")
    }

    private static func readVersion(of appURL: URL) -> String? {
        guard let data = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleShortVersionString"] as? String
    }

    private static func makeController(_ defaults: UserDefaults, clock: UpdateClock, fetcher: UpdateFetcher) -> AppUpdateController {
        AppUpdateController(currentVersion: "0.2.0", defaults: defaults, automaticallyChecksByDefault: true,
                            now: { clock.date }, fetch: { try await fetcher.next() })
    }
}

@MainActor private final class UpdateClock { var date = Date(timeIntervalSince1970: 1_800_000_000) }

private actor UpdateFetcher {
    var count = 0
    var release: AppRelease?
    var failing = false
    init(release: AppRelease?) { self.release = release }
    func set(release: AppRelease?) { self.release = release }
    func set(failing: Bool) { self.failing = failing }
    func next() throws -> AppRelease? {
        count += 1
        if failing { throw AppReleaseClient.Failure.response }
        return release
    }
}

private actor UpdateGate {
    var continuation: CheckedContinuation<AppRelease?, Never>?
    var isWaiting: Bool { continuation != nil }
    func fetch() async -> AppRelease? { await withCheckedContinuation { continuation = $0 } }
    func finish(_ release: AppRelease) { continuation?.resume(returning: release); continuation = nil }
}

private actor DownloadGate {
    var started = false
    func waitUntilCancelled() async throws {
        started = true
        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _states: [AppUpdateInstallState] = []
    var states: [AppUpdateInstallState] { lock.withLock { _states } }
    func record(_ state: AppUpdateInstallState) { lock.withLock { _states.append(state) } }
}

private final class RelaunchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _url: URL?
    private var _pid: Int32?
    var url: URL? { lock.withLock { _url } }
    func record(url: URL, pid: Int32) { lock.withLock { _url = url; _pid = pid } }
}

private final class UpdateHTTPStub: @unchecked Sendable {
    private let lock = NSLock()
    private var status = 200
    private var data = Data()
    private var request: URLRequest?
    var lastRequest: URLRequest? { lock.withLock { request } }
    func set(status: Int, data: Data) { lock.withLock { self.status = status; self.data = data } }
    func response(to request: URLRequest) -> (Int, Data) {
        lock.withLock { self.request = request; return (status, data) }
    }
}

private final class UpdateURLProtocol: URLProtocol, @unchecked Sendable {
    static let stub = UpdateHTTPStub()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.stub.response(to: request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private final class RelaunchTerminationProbeDelegate: NSObject, NSApplicationDelegate {
    private let installedURL: URL
    private let zipURL: URL
    private let suite = "com.deepk.tests.relaunch-probe.\(UUID().uuidString)"
    private var controller: AppUpdateController?
    private var watchdog: Timer?

    init(installedURL: URL, zipURL: URL) {
        self.installedURL = installedURL
        self.zipURL = zipURL
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let hash = try? AppUpdateInstaller.sha256Hex(of: zipURL),
              let release = AppRelease(tag: "v0.6.2", asset: AppReleaseAsset(
                name: zipURL.lastPathComponent,
                downloadURL: URL(string: "https://github.com/Geuni620/deepK/releases/download/v0.6.2/\(zipURL.lastPathComponent)")!,
                checksumURL: nil,
                expectedSHA256: hash,
                size: 1024
              )),
              let defaults = UserDefaults(suiteName: suite) else {
            exit(41)
        }
        let zipURL = self.zipURL
        let installedURL = self.installedURL
        let installer = AppUpdateInstaller(
            downloadZIP: { _, _, progress in
                progress(1.0)
                let copy = zipURL.deletingLastPathComponent().appendingPathComponent("dl-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: zipURL, to: copy)
                return copy
            },
            verifySignature: { _, _ in },
            scheduleRelaunch: AppUpdateInstaller.defaultScheduleRelaunch
        )
        let ctrl = AppUpdateController(
            currentVersion: "0.6.1",
            defaults: defaults,
            automaticallyChecksByDefault: true,
            fetch: { release },
            installer: installer,
            installTargetProvider: { current in
                AppUpdateInstallTarget(
                    bundleURL: installedURL,
                    bundleIdentifier: "com.deepk.app",
                    currentVersion: current,
                    expectedTeamIdentifier: "TEAM123456"
                )
            }
        )
        controller = ctrl
        ctrl.onTerminateForRelaunch = {
            AppUpdateNotice.requestDeferredTermination(on: NSApp)
        }
        // Fail loudly if termination deadlocks instead of completing via shutdown Task.
        watchdog = AppUpdateNotice.scheduleTerminationFailsafe(timeout: 5) {
            exit(42)
        }
        Task { @MainActor in
            _ = await ctrl.check(trigger: .launch)
            ctrl.installAvailableUpdate()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            UserDefaults.standard.removePersistentDomain(forName: suite)
            watchdog?.invalidate()
            watchdog = nil
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor
private final class TerminationFailsafeProbeDelegate: NSObject, NSApplicationDelegate {
    private var failsafe: Timer?
    private var watchdog: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Deliberately reproduce the dispatch_main_queue deadlock by calling terminate inside a @MainActor Task.
        Task { @MainActor in
            NSApp.terminate(nil)
        }
        watchdog = Timer(timeInterval: 3, repeats: false) { _ in
            exit(43)
        }
        if let watchdog {
            RunLoop.main.add(watchdog, forMode: .common)
            RunLoop.main.add(watchdog, forMode: .modalPanel)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        failsafe = AppUpdateNotice.scheduleTerminationFailsafe(timeout: 0.25) { [weak self, weak sender] in
            self?.watchdog?.invalidate()
            self?.watchdog = nil
            sender?.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
