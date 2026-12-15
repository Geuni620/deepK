import Foundation
import Observation

@MainActor
@Observable
final class AppUpdateController {
    enum CheckTrigger: Equatable { case launch, background, manual }
    enum CheckResult: Equatable { case skipped, checked, failed, cancelled }

    private enum Key {
        static let automatic = "automaticallyChecksForUpdates"
        static let lastAttempt = "updateLastAttempt"
        static let lastSucceeded = "updateLastSucceeded"
        static let cachedTag = "updateAvailableTag"
        static let notifiedVersion = "updateNotifiedVersion"
        static let skippedVersion = "updateSkippedVersion"
    }

    let currentVersion: AppVersion?
    private(set) var automaticallyChecks: Bool
    private(set) var availableRelease: AppRelease?
    private(set) var isChecking = false
    private(set) var installState: AppUpdateInstallState = .idle
    private(set) var statusMessage = DKLocalized("업데이트 확인 전")

    var isInstalling: Bool { installState.isBusy }

    @ObservationIgnored var onStateChange: (() -> Void)?
    /// Return true only when a notice was actually shown. Busy UI can defer it.
    @ObservationIgnored var onUpdateAvailable: ((AppRelease) -> Bool)?
    @ObservationIgnored var onTerminateForRelaunch: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable () async throws -> AppRelease?
    @ObservationIgnored private let installer: AppUpdateInstaller
    @ObservationIgnored private let installTargetProvider: @Sendable (AppVersion) -> AppUpdateInstallTarget
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var installGeneration: UInt64 = 0
    @ObservationIgnored private var presentedVersionInSession: AppVersion?

    init(
        currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        defaults: UserDefaults = .standard,
        automaticallyChecksByDefault: Bool = Bundle.main.bundleIdentifier == "com.deepk.app",
        now: @escaping () -> Date = Date.init,
        fetch: @escaping @Sendable () async throws -> AppRelease? = { try await AppReleaseClient().latestRelease() },
        installer: AppUpdateInstaller = AppUpdateInstaller(),
        installTargetProvider: @escaping @Sendable (AppVersion) -> AppUpdateInstallTarget = AppUpdateInstallTarget.current(currentVersion:)
    ) {
        self.currentVersion = currentVersion.flatMap(AppVersion.init)
        self.defaults = defaults
        self.fetch = fetch
        self.installer = installer
        self.installTargetProvider = installTargetProvider
        self.now = now
        automaticallyChecks = defaults.object(forKey: Key.automatic) as? Bool ?? automaticallyChecksByDefault
        if let tag = defaults.string(forKey: Key.cachedTag), let cached = AppRelease(tag: tag),
           let current = self.currentVersion, cached.version > current {
            availableRelease = cached
            statusMessage = DKFormat("새 버전 %1$@을 사용할 수 있습니다", cached.version)
        } else if self.currentVersion == nil {
            statusMessage = DKLocalized("앱 버전 정보를 확인할 수 없습니다")
        }
    }

    func start() {
        guard automaticallyChecks, currentVersion != nil, pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            var firstCheck = true
            while !Task.isCancelled {
                let trigger: CheckTrigger = firstCheck ? .launch : .background
                firstCheck = false
                await self?.check(trigger: trigger)
                do { try await Task.sleep(for: .seconds(3_600)) }
                catch { break }
            }
        }
    }

    deinit {
        pollingTask?.cancel()
        installTask?.cancel()
    }

    func stop() {
        generation &+= 1
        pollingTask?.cancel()
        pollingTask = nil
        if installState.canCancel {
            installGeneration &+= 1
            installTask?.cancel()
            installTask = nil
            installState = .idle
        }
        if isChecking {
            statusMessage = availableRelease.map { DKFormat("새 버전 %1$@을 사용할 수 있습니다", $0.version) } ?? DKLocalized("업데이트 확인 전")
        }
        isChecking = false
        onStateChange?()
    }

    func setAutomaticallyChecks(_ enabled: Bool) {
        automaticallyChecks = enabled
        defaults.set(enabled, forKey: Key.automatic)
        if enabled {
            start()
        } else {
            pollingTask?.cancel()
            pollingTask = nil
        }
        onStateChange?()
    }

    @discardableResult
    func check(manual: Bool = false) async -> CheckResult {
        await check(trigger: manual ? .manual : .background)
    }

    @discardableResult
    func check(trigger: CheckTrigger) async -> CheckResult {
        guard !isChecking, !isInstalling, let currentVersion else { return .skipped }
        switch trigger {
        case .launch:
            guard automaticallyChecks else { return .skipped }
        case .background:
            guard automaticallyChecks else { return .skipped }
            notifyIfNeeded()
            if let lastAttempt = defaults.object(forKey: Key.lastAttempt) as? Date {
                let elapsed = now().timeIntervalSince(lastAttempt)
                let interval: TimeInterval = defaults.bool(forKey: Key.lastSucceeded) ? 86_400 : 3_600
                if elapsed >= 0 && elapsed < interval { return .skipped }
            }
        case .manual:
            break
        }

        let requestGeneration = generation
        let previousStatus = statusMessage
        isChecking = true
        statusMessage = DKLocalized("업데이트 확인 중…")
        onStateChange?()
        defer {
            if generation == requestGeneration {
                isChecking = false
                onStateChange?()
            }
        }
        do {
            let release = try await fetch()
            guard !Task.isCancelled, generation == requestGeneration else {
                if generation == requestGeneration { statusMessage = previousStatus }
                return .cancelled
            }
            defaults.set(now(), forKey: Key.lastAttempt)
            defaults.set(true, forKey: Key.lastSucceeded)
            if let release, release.version > currentVersion {
                availableRelease = release
                defaults.set(release.tag, forKey: Key.cachedTag)
                statusMessage = DKFormat("새 버전 %1$@을 사용할 수 있습니다", release.version)
                if trigger != .manual { notifyIfNeeded() }
            } else {
                availableRelease = nil
                defaults.removeObject(forKey: Key.cachedTag)
                statusMessage = release == nil ? DKLocalized("공개 업데이트 정보를 찾지 못했습니다") : DKLocalized("현재 버전보다 새로운 업데이트가 없습니다")
            }
            return .checked
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else {
                if generation == requestGeneration { statusMessage = previousStatus }
                return .cancelled
            }
            defaults.set(now(), forKey: Key.lastAttempt)
            defaults.set(false, forKey: Key.lastSucceeded)
            statusMessage = (error as? AppReleaseClient.Failure) == .rateLimited
                ? DKLocalized("업데이트 서버가 바쁩니다. 잠시 후 다시 확인해 주세요")
                : DKLocalized("업데이트를 확인하지 못했습니다. 잠시 후 다시 시도해 주세요")
            // Even if the launch check is offline, ask about an already known newer release once on launch.
            if trigger == .launch { notifyIfNeeded() }
            return .failed
        }
    }

    func installAvailableUpdate() {
        guard !isInstalling, let currentVersion else { return }
        installGeneration &+= 1
        let activeGeneration = installGeneration
        let knownRelease = availableRelease
        installState = .checking
        onStateChange?()

        installTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.installGeneration == activeGeneration {
                    self.installTask = nil
                }
            }
            do {
                let targetRelease: AppRelease
                if let known = knownRelease, known.asset != nil, known.version > currentVersion {
                    targetRelease = known
                } else {
                    guard let fresh = try await self.fetch(),
                          fresh.version > currentVersion,
                          fresh.asset != nil else {
                        throw AppUpdateInstallError.missingAsset
                    }
                    guard !Task.isCancelled, self.installGeneration == activeGeneration else { return }
                    self.availableRelease = fresh
                    self.defaults.set(fresh.tag, forKey: Key.cachedTag)
                    targetRelease = fresh
                }

                let target = self.installTargetProvider(currentVersion)
                try await self.installer.install(release: targetRelease, target: target) { [weak self] state in
                    Task { @MainActor [weak self] in
                        guard let self, self.installGeneration == activeGeneration else { return }
                        self.installState = state
                        self.onStateChange?()
                    }
                }
                guard !Task.isCancelled, self.installGeneration == activeGeneration else { return }
                self.installState = .relaunching
                self.onStateChange?()
                self.onTerminateForRelaunch?()
            } catch is CancellationError {
                guard self.installGeneration == activeGeneration else { return }
                self.installState = .idle
                self.onStateChange?()
            } catch {
                guard self.installGeneration == activeGeneration else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? AppUpdateInstallError.downloadFailed.localizedDescription
                self.installState = .failed(message)
                self.onStateChange?()
            }
        }
    }

    func cancelInstall() {
        guard installState.canCancel else { return }
        installGeneration &+= 1
        installTask?.cancel()
        installTask = nil
        installState = .idle
        onStateChange?()
    }

    func resetInstallError() {
        if case .failed = installState {
            installState = .idle
            onStateChange?()
        }
    }

    func didPresent(_ release: AppRelease) {
        guard release.version == availableRelease?.version else { return }
        presentedVersionInSession = release.version
        defaults.set(release.version.description, forKey: Key.notifiedVersion)
    }

    /// The user declined this version: automatic checks stop announcing it. A newer release is announced again,
    /// and the menu bar item and manual checks still offer the skipped version.
    func skip(_ release: AppRelease) {
        guard release.version == availableRelease?.version else { return }
        defaults.set(release.version.description, forKey: Key.skippedVersion)
    }

    private func notifyIfNeeded() {
        guard automaticallyChecks, !isInstalling, let release = availableRelease,
              presentedVersionInSession != release.version,
              defaults.string(forKey: Key.skippedVersion) != release.version.description,
              onUpdateAvailable?(release) == true else { return }
        didPresent(release)
    }
}
