import CryptoKit
import Foundation
import Security

enum AppUpdateInstallState: Equatable, Sendable {
    case idle
    case checking
    case downloading(progress: Double?)
    case verifying
    case installing
    case relaunching
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing, .relaunching:
            return true
        case .idle, .failed:
            return false
        }
    }

    var canCancel: Bool {
        switch self {
        case .checking, .downloading:
            return true
        case .idle, .verifying, .installing, .relaunching, .failed:
            return false
        }
    }
}

enum AppUpdateInstallError: Error, Equatable, LocalizedError {
    case devBuildUnsupported
    case readOnlyLocation
    case unwritableLocation
    case invalidInstallLocation
    case missingAsset
    case invalidDownloadURL
    case downloadFailed
    case fileTooLarge
    case missingChecksum
    case checksumMismatch
    case extractionFailed
    case invalidAppBundle
    case versionMismatch
    case unsupportedMacOS(String)
    case signatureVerificationFailed
    case replaceFailed
    case relaunchFailed

    var errorDescription: String? {
        switch self {
        case .devBuildUnsupported:
            DKLocalized("개발 버전(deepK Dev)은 자동 업데이트를 지원하지 않습니다.")
        case .readOnlyLocation:
            DKLocalized("읽기 전용 위치에서 실행 중이라 자동으로 업데이트할 수 없습니다. 응용 프로그램 폴더로 옮긴 뒤 다시 시도해 주세요.")
        case .unwritableLocation:
            DKLocalized("현재 앱 위치에 쓰기 권한이 없어 자동으로 업데이트할 수 없습니다. 릴리스 페이지에서 직접 업데이트해 주세요.")
        case .invalidInstallLocation:
            DKLocalized("현재 실행 경로에서는 자동 업데이트를 진행할 수 없습니다. 릴리스 페이지에서 직접 업데이트해 주세요.")
        case .missingAsset:
            DKLocalized("설치할 업데이트 파일을 찾지 못했습니다. 잠시 후 다시 시도해 주세요.")
        case .invalidDownloadURL:
            DKLocalized("신뢰할 수 없는 다운로드 주소라 업데이트를 중단했습니다.")
        case .downloadFailed:
            DKLocalized("업데이트 파일을 내려받지 못했습니다. 네트워크 연결을 확인한 뒤 다시 시도해 주세요.")
        case .fileTooLarge:
            DKLocalized("업데이트 파일 크기가 허용 범위를 초과해 중단했습니다.")
        case .missingChecksum:
            DKLocalized("업데이트 파일의 무결성 검증 정보를 찾지 못해 중단했습니다.")
        case .checksumMismatch:
            DKLocalized("내려받은 업데이트 파일의 무결성 확인에 실패했습니다. 다시 시도해 주세요.")
        case .extractionFailed:
            DKLocalized("업데이트 파일 압축을 풀지 못했습니다.")
        case .invalidAppBundle:
            DKLocalized("내려받은 앱 번들이 올바르지 않아 업데이트를 중단했습니다.")
        case .versionMismatch:
            DKLocalized("내려받은 앱 버전이 예상과 달라 업데이트를 중단했습니다.")
        case .unsupportedMacOS(let required):
            DKFormat("이 업데이트는 macOS %1$@ 이상이 필요합니다.", required)
        case .signatureVerificationFailed:
            DKLocalized("업데이트 앱의 코드 서명 검증에 실패해 설치를 중단했습니다.")
        case .replaceFailed:
            DKLocalized("앱을 교체하지 못했습니다. 릴리스 페이지에서 직접 업데이트해 주세요.")
        case .relaunchFailed:
            DKLocalized("업데이트 설치는 마쳤지만 앱을 다시 열지 못했습니다. deepK를 직접 다시 열어 주세요.")
        }
    }
}

struct AppUpdateInstallTarget: Equatable, Sendable {
    let bundleURL: URL
    let bundleIdentifier: String?
    let currentVersion: AppVersion
    let expectedTeamIdentifier: String?

    static func current(currentVersion: AppVersion) -> AppUpdateInstallTarget {
        AppUpdateInstallTarget(
            bundleURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            currentVersion: currentVersion,
            expectedTeamIdentifier: AppUpdateInstaller.currentProcessTeamIdentifier()
        )
    }
}

struct AppUpdateInstaller: Sendable {
    static let maxDownloadBytes: Int64 = 250 * 1024 * 1024
    static let maxChecksumBytes = 4_096

    typealias ProgressHandler = @Sendable (AppUpdateInstallState) -> Void
    typealias DownloadZIPHandler = @Sendable (URL, Int64?, @escaping @Sendable (Double?) -> Void) async throws -> URL
    typealias FetchChecksumHandler = @Sendable (URL) async throws -> String
    typealias ExtractZIPHandler = @Sendable (URL, URL) async throws -> Void
    typealias VerifySignatureHandler = @Sendable (URL, AppUpdateInstallTarget) throws -> Void
    typealias ReplaceAppHandler = @Sendable (URL, URL) throws -> Void
    typealias ScheduleRelaunchHandler = @Sendable (URL, Int32) throws -> Void

    private let downloadZIP: DownloadZIPHandler
    private let fetchChecksum: FetchChecksumHandler
    private let extractZIP: ExtractZIPHandler
    private let verifySignature: VerifySignatureHandler
    private let replaceApp: ReplaceAppHandler
    private let scheduleRelaunch: ScheduleRelaunchHandler

    init(
        downloadZIP: @escaping DownloadZIPHandler = AppUpdateInstaller.defaultDownloadZIP,
        fetchChecksum: @escaping FetchChecksumHandler = AppUpdateInstaller.defaultFetchChecksum,
        extractZIP: @escaping ExtractZIPHandler = AppUpdateInstaller.defaultExtractZIP,
        verifySignature: @escaping VerifySignatureHandler = AppUpdateInstaller.defaultVerifySignature,
        replaceApp: @escaping ReplaceAppHandler = AppUpdateInstaller.defaultReplaceApp,
        scheduleRelaunch: @escaping ScheduleRelaunchHandler = AppUpdateInstaller.defaultScheduleRelaunch
    ) {
        self.downloadZIP = downloadZIP
        self.fetchChecksum = fetchChecksum
        self.extractZIP = extractZIP
        self.verifySignature = verifySignature
        self.replaceApp = replaceApp
        self.scheduleRelaunch = scheduleRelaunch
    }

    static func validateInstallEligibility(
        target: AppUpdateInstallTarget,
        fileManager: FileManager = .default
    ) throws {
        if target.bundleIdentifier == "com.deepk.app.dev" {
            throw AppUpdateInstallError.devBuildUnsupported
        }
        guard target.bundleURL.pathExtension == "app",
              let bundleID = target.bundleIdentifier, !bundleID.isEmpty else {
            throw AppUpdateInstallError.invalidInstallLocation
        }
        let path = target.bundleURL.standardizedFileURL.path
        if path.contains("/AppTranslocation/") {
            throw AppUpdateInstallError.readOnlyLocation
        }
        if (try? target.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true {
            throw AppUpdateInstallError.readOnlyLocation
        }
        let parent = target.bundleURL.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path) else {
            throw AppUpdateInstallError.unwritableLocation
        }
    }

    func install(
        release: AppRelease,
        target: AppUpdateInstallTarget,
        onState: @escaping ProgressHandler
    ) async throws {
        try Self.validateInstallEligibility(target: target)
        guard release.version > target.currentVersion else {
            throw AppUpdateInstallError.versionMismatch
        }
        guard let asset = release.asset else {
            throw AppUpdateInstallError.missingAsset
        }
        guard AppReleaseClient.isAllowedDownloadURL(asset.downloadURL) else {
            throw AppUpdateInstallError.invalidDownloadURL
        }
        if let checksumURL = asset.checksumURL, !AppReleaseClient.isAllowedDownloadURL(checksumURL) {
            throw AppUpdateInstallError.invalidDownloadURL
        }
        if let size = asset.size, size > Self.maxDownloadBytes {
            throw AppUpdateInstallError.fileTooLarge
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("deepk-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: stagingRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        onState(.downloading(progress: 0))
        let downloadedTempURL = try await downloadZIP(asset.downloadURL, asset.size) { progress in
            onState(.downloading(progress: progress))
        }
        try Task.checkCancellation()

        let zipURL = stagingRoot.appendingPathComponent(asset.name)
        do {
            if downloadedTempURL.standardizedFileURL != zipURL.standardizedFileURL {
                try FileManager.default.moveItem(at: downloadedTempURL, to: zipURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: downloadedTempURL)
            throw AppUpdateInstallError.downloadFailed
        }

        onState(.verifying)
        let expectedHash = try await resolveExpectedSHA256(for: asset)
        try Task.checkCancellation()

        let actualHash = try Self.sha256Hex(of: zipURL)
        guard actualHash == expectedHash else {
            throw AppUpdateInstallError.checksumMismatch
        }

        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(
            at: extractDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try await extractZIP(zipURL, extractDir)
        try Task.checkCancellation()

        let extractedAppURL = try Self.locateAndValidateExtractedApp(
            in: extractDir,
            expectedVersion: release.version,
            target: target
        )
        try verifySignature(extractedAppURL, target)
        try Task.checkCancellation()

        onState(.installing)
        try replaceApp(extractedAppURL, target.bundleURL)

        onState(.relaunching)
        do {
            try scheduleRelaunch(target.bundleURL, ProcessInfo.processInfo.processIdentifier)
        } catch {
            throw AppUpdateInstallError.relaunchFailed
        }
    }

    private func resolveExpectedSHA256(for asset: AppReleaseAsset) async throws -> String {
        var fileHash: String?
        if let checksumURL = asset.checksumURL {
            let text = try await fetchChecksum(checksumURL)
            guard let parsed = AppReleaseClient.parseSHA256File(text, expectedFileName: asset.name) else {
                throw AppUpdateInstallError.checksumMismatch
            }
            fileHash = parsed
        }
        let apiHash = asset.expectedSHA256
        if let fileHash, let apiHash, fileHash != apiHash {
            throw AppUpdateInstallError.checksumMismatch
        }
        guard let expected = fileHash ?? apiHash else {
            throw AppUpdateInstallError.missingChecksum
        }
        return expected
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func locateAndValidateExtractedApp(
        in extractDir: URL,
        expectedVersion: AppVersion,
        target: AppUpdateInstallTarget,
        operatingSystemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) throws -> URL {
        let fileManager = FileManager.default
        let candidate = extractDir.appendingPathComponent("deepK.app", isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else {
            throw AppUpdateInstallError.invalidAppBundle
        }
        let values = try candidate.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else {
            throw AppUpdateInstallError.invalidAppBundle
        }

        try verifyNoEscapingSymlinks(in: candidate)

        let infoPlistURL = candidate.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppUpdateInstallError.invalidAppBundle
        }
        guard let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == target.bundleIdentifier else {
            throw AppUpdateInstallError.invalidAppBundle
        }
        guard let versionString = plist["CFBundleShortVersionString"] as? String,
              let bundleVersion = AppVersion(versionString),
              bundleVersion == expectedVersion,
              bundleVersion > target.currentVersion else {
            throw AppUpdateInstallError.versionMismatch
        }
        if let minimumVersion = plist["LSMinimumSystemVersion"] as? String,
           let parsedMinimum = parseOSVersion(minimumVersion),
           !isOperatingSystem(operatingSystemVersion, atLeast: parsedMinimum) {
            throw AppUpdateInstallError.unsupportedMacOS(minimumVersion)
        }

        let executableName = (plist["CFBundleExecutable"] as? String) ?? "deepK"
        let executableURL = candidate.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard fileManager.isExecutableFile(atPath: executableURL.path) else {
            throw AppUpdateInstallError.invalidAppBundle
        }
        return candidate
    }

    private static func verifyNoEscapingSymlinks(in rootURL: URL) throws {
        let fileManager = FileManager.default
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw AppUpdateInstallError.invalidAppBundle
        }
        for case let itemURL as URL in enumerator {
            let values = try itemURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                let targetPath = try fileManager.destinationOfSymbolicLink(atPath: itemURL.path)
                let resolvedTarget = URL(fileURLWithPath: targetPath, relativeTo: itemURL.deletingLastPathComponent())
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                    .path
                if resolvedTarget != resolvedRoot && !resolvedTarget.hasPrefix(rootPrefix) {
                    throw AppUpdateInstallError.invalidAppBundle
                }
            }
        }
    }

    static func parseOSVersion(_ text: String) -> OperatingSystemVersion? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        return OperatingSystemVersion(
            majorVersion: parts[0],
            minorVersion: parts.count > 1 ? parts[1] : 0,
            patchVersion: parts.count > 2 ? parts[2] : 0
        )
    }

    static func isOperatingSystem(_ current: OperatingSystemVersion, atLeast minimum: OperatingSystemVersion) -> Bool {
        if current.majorVersion != minimum.majorVersion { return current.majorVersion > minimum.majorVersion }
        if current.minorVersion != minimum.minorVersion { return current.minorVersion > minimum.minorVersion }
        return current.patchVersion >= minimum.patchVersion
    }

    static func currentProcessTeamIdentifier() -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
              !teamID.isEmpty else {
            return nil
        }
        return teamID
    }

    static func defaultVerifySignature(appURL: URL, target: AppUpdateInstallTarget) throws {
        guard let bundleID = target.bundleIdentifier, !bundleID.isEmpty,
              let teamID = target.expectedTeamIdentifier, !teamID.isEmpty else {
            throw AppUpdateInstallError.signatureVerificationFailed
        }
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode else {
            throw AppUpdateInstallError.signatureVerificationFailed
        }
        // Require the exact same bundle ID, Apple Developer ID chain, and Team ID so TCC permissions stay valid.
        let requirementText = """
        identifier "\(bundleID)" and anchor apple generic and \
        certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and \
        certificate leaf[field.1.2.840.113635.100.6.1.13] and \
        certificate leaf[subject.OU] = "\(teamID)"
        """
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else {
            throw AppUpdateInstallError.signatureVerificationFailed
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(staticCode, flags, requirement)
        guard status == errSecSuccess else {
            throw AppUpdateInstallError.signatureVerificationFailed
        }
    }

    static func defaultExtractZIP(zipURL: URL, extractDir: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zipURL.path, extractDir.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: AppUpdateInstallError.extractionFailed)
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: AppUpdateInstallError.extractionFailed)
            }
        }
    }

    static func defaultReplaceApp(stagedAppURL: URL, destinationURL: URL) throws {
        let fileManager = FileManager.default
        let replacementDir: URL
        do {
            replacementDir = try fileManager.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: destinationURL,
                create: true
            )
        } catch {
            throw AppUpdateInstallError.replaceFailed
        }
        defer { try? fileManager.removeItem(at: replacementDir) }

        let sameVolumeCandidate = replacementDir.appendingPathComponent(destinationURL.lastPathComponent, isDirectory: true)
        do {
            try fileManager.copyItem(at: stagedAppURL, to: sameVolumeCandidate)
            _ = try fileManager.replaceItemAt(
                destinationURL,
                withItemAt: sameVolumeCandidate,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
        } catch {
            throw AppUpdateInstallError.replaceFailed
        }
    }

    static func defaultScheduleRelaunch(bundleURL: URL, pid: Int32) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "i=0; while /bin/kill -0 \"$1\" 2>/dev/null && [ \"$i\" -lt 150 ]; do /bin/sleep 0.1; i=$((i + 1)); done; /usr/bin/open \"$0\"",
            bundleURL.path,
            String(pid),
        ]
        try process.run()
    }

    static func defaultFetchChecksum(url: URL) async throws -> String {
        guard AppReleaseClient.isAllowedDownloadURL(url) else {
            throw AppUpdateInstallError.invalidDownloadURL
        }
        let delegate = AllowedRedirectDelegate()
        let configuration = Self.ephemeralDownloadConfiguration()
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("deepK-update-checker", forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if delegate.rejectedRedirect { throw AppUpdateInstallError.invalidDownloadURL }
            throw AppUpdateInstallError.downloadFailed
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count <= maxChecksumBytes,
              let text = String(data: data, encoding: .utf8) else {
            throw AppUpdateInstallError.downloadFailed
        }
        return text
    }

    static func defaultDownloadZIP(
        url: URL,
        expectedSize: Int64?,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> URL {
        guard AppReleaseClient.isAllowedDownloadURL(url) else {
            throw AppUpdateInstallError.invalidDownloadURL
        }
        let delegate = ReleaseDownloadDelegate(
            expectedSize: expectedSize,
            maxBytes: maxDownloadBytes,
            onProgress: onProgress
        )
        let configuration = Self.ephemeralDownloadConfiguration()
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("deepK-update-checker", forHTTPHeaderField: "User-Agent")

        try Task.checkCancellation()
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.attach(continuation: continuation, session: session)
                task.resume()
            }
        } onCancel: {
            task.cancel()
            delegate.cancel()
        }
    }

    private static func ephemeralDownloadConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return configuration
    }
}

private final class AllowedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _rejectedRedirect = false
    var rejectedRedirect: Bool { lock.withLock { _rejectedRedirect } }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, AppReleaseClient.isAllowedDownloadURL(url) {
            completionHandler(request)
        } else {
            lock.withLock { _rejectedRedirect = true }
            completionHandler(nil)
        }
    }
}

private final class ReleaseDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let expectedSize: Int64?
    private let maxBytes: Int64
    private let onProgress: @Sendable (Double?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var pendingResult: Result<URL, Error>?
    private var lastReportedPercent = -1
    private var customError: Error?

    init(expectedSize: Int64?, maxBytes: Int64, onProgress: @escaping @Sendable (Double?) -> Void) {
        self.expectedSize = expectedSize
        self.maxBytes = maxBytes
        self.onProgress = onProgress
    }

    func attach(continuation: CheckedContinuation<URL, Error>, session: URLSession) {
        let immediate: Result<URL, Error>? = lock.withLock {
            if let pending = pendingResult {
                pendingResult = nil
                return pending
            }
            self.continuation = continuation
            self.session = session
            return nil
        }
        if let immediate {
            session.invalidateAndCancel()
            switch immediate {
            case .success(let url): continuation.resume(returning: url)
            case .failure(let error): continuation.resume(throwing: error)
            }
        }
    }

    func cancel() {
        finish(with: .failure(CancellationError()), invalidateImmediately: true)
    }

    private func finish(with result: Result<URL, Error>, invalidateImmediately: Bool = false) {
        let (cont, sess): (CheckedContinuation<URL, Error>?, URLSession?) = lock.withLock {
            if let cont = continuation {
                let pair = (cont, session)
                continuation = nil
                session = nil
                return pair
            }
            if pendingResult == nil { pendingResult = result }
            return (nil, session)
        }
        if invalidateImmediately {
            sess?.invalidateAndCancel()
        } else {
            sess?.finishTasksAndInvalidate()
        }
        guard let cont else { return }
        switch result {
        case .success(let url): cont.resume(returning: url)
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, AppReleaseClient.isAllowedDownloadURL(url) {
            completionHandler(request)
        } else {
            lock.withLock { customError = AppUpdateInstallError.invalidDownloadURL }
            task.cancel()
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let denominator = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (expectedSize ?? -1)
        if totalBytesWritten > maxBytes || (denominator > 0 && denominator > maxBytes) {
            lock.withLock { customError = AppUpdateInstallError.fileTooLarge }
            downloadTask.cancel()
            return
        }
        guard denominator > 0 else {
            onProgress(nil)
            return
        }
        let fraction = min(max(Double(totalBytesWritten) / Double(denominator), 0), 1)
        let percent = Int((fraction * 100).rounded(.down))
        let shouldReport: Bool = lock.withLock {
            guard percent > lastReportedPercent else { return false }
            lastReportedPercent = percent
            return true
        }
        if shouldReport { onProgress(fraction) }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(with: .failure(AppUpdateInstallError.downloadFailed))
            return
        }
        if let size = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init),
           size > maxBytes {
            finish(with: .failure(AppUpdateInstallError.fileTooLarge))
            return
        }
        let preserved = FileManager.default.temporaryDirectory
            .appendingPathComponent("deepk-download-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: preserved)
            onProgress(1)
            finish(with: .success(preserved))
        } catch {
            finish(with: .failure(AppUpdateInstallError.downloadFailed))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if let custom = lock.withLock({ customError }) {
            finish(with: .failure(custom))
            return
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            finish(with: .failure(CancellationError()))
            return
        }
        finish(with: .failure(AppUpdateInstallError.downloadFailed))
    }
}
