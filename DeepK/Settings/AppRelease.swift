import Foundation

/// Public releases use stable major.minor.patch tags. Compare numbers, not strings.
struct AppVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ text: String) {
        let value = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                  part.count == 1 || part.first != "0", let number = Int(part) else { return nil }
            numbers.append(number)
        }
        major = numbers[0]; minor = numbers[1]; patch = numbers[2]
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct AppReleaseAsset: Equatable, Sendable {
    let name: String
    let downloadURL: URL
    let checksumURL: URL?
    let expectedSHA256: String?
    let size: Int64?
}

struct AppRelease: Equatable, Sendable {
    let tag: String
    let version: AppVersion
    let asset: AppReleaseAsset?

    init?(tag: String, asset: AppReleaseAsset? = nil) {
        guard let version = AppVersion(tag) else { return nil }
        self.tag = tag
        self.version = version
        self.asset = asset
    }

    /// Construct the destination locally rather than opening a URL from the API response.
    var pageURL: URL { URL(string: "https://github.com/Geuni620/deepK/releases/tag/\(tag)")! }
}

struct AppReleaseClient: Sendable {
    static let endpoint = URL(string: "https://api.github.com/repos/Geuni620/deepK/releases/latest")!
    private static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
    ]

    enum Failure: Error, Equatable {
        case response
        case rateLimited
        case invalidRelease
    }

    private let session: URLSession

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    init(session: URLSession? = nil) {
        self.session = session ?? Self.defaultSession
    }

    func latestRelease() async throws -> AppRelease? {
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("deepK-update-checker", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw Failure.response }
        if response.statusCode == 404 { return nil }
        if response.statusCode == 403 || response.statusCode == 429 { throw Failure.rateLimited }
        guard response.statusCode == 200 else { throw Failure.response }
        return try Self.decode(data)
    }

    static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return allowedDownloadHosts.contains(host)
    }

    static func normalizedSHA256(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = trimmed.hasPrefix("sha256:") ? String(trimmed.dropFirst("sha256:".count)) : trimmed
        guard hex.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return hex
    }

    /// Parses `shasum -a 256` output (`<64-hex>  <filename>`) and verifies the file name matches.
    static func parseSHA256File(_ text: String, expectedFileName: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2,
                  let digest = normalizedSHA256(String(parts[0])) else { continue }
            var fileName = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if fileName.hasPrefix("*") { fileName.removeFirst() }
            if (fileName as NSString).lastPathComponent == expectedFileName {
                return digest
            }
        }
        return nil
    }

    private static func isSafeAssetName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.contains("..") else { return false }
        return name.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || byte == 45 || byte == 46 || byte == 95
        }
    }

    static func decode(_ data: Data) throws -> AppRelease? {
        guard data.count <= 1_048_576 else { throw Failure.invalidRelease }
        struct Payload: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: String
                let digest: String?
                let size: Int64?
            }
            let tag_name: String
            let draft: Bool
            let prerelease: Bool
            let assets: [Asset]
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { throw Failure.invalidRelease }
        guard !payload.draft, !payload.prerelease else { return nil }
        guard let baseRelease = AppRelease(tag: payload.tag_name) else { throw Failure.invalidRelease }
        let prefix = "deepK-distribution-\(baseRelease.version)-arm64-"
        // A published tag without its installable app is not an available update.
        guard let zipAsset = payload.assets.first(where: { asset in
            guard isSafeAssetName(asset.name), asset.name.hasPrefix(prefix), asset.name.hasSuffix(".zip") else {
                return false
            }
            return asset.browser_download_url == "https://github.com/Geuni620/deepK/releases/download/\(baseRelease.tag)/\(asset.name)"
        }), let downloadURL = URL(string: zipAsset.browser_download_url) else { return nil }

        let stem = String(zipAsset.name.dropLast(".zip".count))
        let checksumName = "\(stem).sha256"
        let checksumURL: URL? = payload.assets.first(where: { asset in
            asset.name == checksumName
                && asset.browser_download_url == "https://github.com/Geuni620/deepK/releases/download/\(baseRelease.tag)/\(checksumName)"
        }).flatMap { URL(string: $0.browser_download_url) }

        let releaseAsset = AppReleaseAsset(
            name: zipAsset.name,
            downloadURL: downloadURL,
            checksumURL: checksumURL,
            expectedSHA256: normalizedSHA256(zipAsset.digest),
            size: zipAsset.size
        )
        return AppRelease(tag: payload.tag_name, asset: releaseAsset)
    }
}
