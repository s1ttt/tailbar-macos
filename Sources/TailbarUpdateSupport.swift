import Foundation

// Shared between Tailbar.app and the root TailbarHelper daemon: app update
// status/response models, semver comparison and GitHub release parsing. The
// actual privileged installation lives in Sources/Helper/HelperUpdater.swift.
enum TailbarUpdateConstants {
    static let repository = "s1ttt/tailbar-macos"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let releaseDownloadBaseURL = "https://github.com/\(repository)/releases/download"
    static let appBundlePath = "/Applications/Tailbar.app"
    static let helperDirectoryPath = "/Library/PrivilegedHelperTools/app.tailbar.helper"
    static let helperPlistPath = "/Library/LaunchDaemons/app.tailbar.helperd.plist"
    static let updateStateDirectory = "/Library/Application Support/Tailbar/update"
    static let updateStatusPath = updateStateDirectory + "/status.json"
}

enum AppUpdatePhase: String, Codable, Equatable {
    case idle
    case checking
    case downloading
    case verifying
    case installing
    case restartingHelper = "restarting-helper"
    case installed
    case failed

    var isActive: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing, .restartingHelper: return true
        case .idle, .installed, .failed: return false
        }
    }
}

struct AppUpdateStatus: Codable, Equatable {
    var phase: AppUpdatePhase
    var targetVersion: String?
    var message: String?
    var error: String?
    var updatedAt: TimeInterval?

    init(
        phase: AppUpdatePhase = .idle,
        targetVersion: String? = nil,
        message: String? = nil,
        error: String? = nil,
        updatedAt: TimeInterval? = nil
    ) {
        self.phase = phase
        self.targetVersion = targetVersion
        self.message = message
        self.error = error
        self.updatedAt = updatedAt
    }
}

struct TailbarGitHubRelease: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        let name: String
    }

    let tagName: String
    let htmlURL: String?
    let assets: [Asset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case assets
    }

    var version: String? {
        guard tagName.hasPrefix("v") else { return nil }
        return normalizedAppVersion(tagName)
    }

    func containsAsset(named name: String) -> Bool {
        assets?.contains(where: { $0.name == name }) ?? false
    }
}

enum TailbarUpdateSupportError: LocalizedError, Equatable {
    case invalidVersion(String)
    case invalidReleaseTag(String)
    case missingReleaseAsset(String)
    case invalidChecksum(String)

    var errorDescription: String? {
        switch self {
        case .invalidVersion(let raw):
            return "Invalid Tailbar version: \(raw)"
        case .invalidReleaseTag(let raw):
            return "GitHub release has an invalid tag: \(raw)"
        case .missingReleaseAsset(let name):
            return "Latest Tailbar release is missing the asset \(name)"
        case .invalidChecksum(let reason):
            return "Invalid SHA-256 file: \(reason)"
        }
    }
}

func normalizedAppVersion(_ raw: String?) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    if text.hasPrefix("v") { text.removeFirst() }
    if let cutoff = text.firstIndex(where: { $0 == "-" || $0 == "+" }) {
        text = String(text[..<cutoff])
    }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...4).contains(parts.count) else { return nil }
    for part in parts {
        guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    }
    return text
}

func compareAppVersions(_ lhs: String, _ rhs: String) -> ComparisonResult? {
    guard let left = normalizedAppVersion(lhs), let right = normalizedAppVersion(rhs) else { return nil }
    let leftParts = left.split(separator: ".").compactMap { Int($0) }
    let rightParts = right.split(separator: ".").compactMap { Int($0) }
    guard leftParts.count == left.split(separator: ".").count,
          rightParts.count == right.split(separator: ".").count else { return nil }
    for index in 0..<max(leftParts.count, rightParts.count) {
        let l = index < leftParts.count ? leftParts[index] : 0
        let r = index < rightParts.count ? rightParts[index] : 0
        if l < r { return .orderedAscending }
        if l > r { return .orderedDescending }
    }
    return .orderedSame
}

func isNewerAppVersion(_ candidate: String?, than current: String?) -> Bool {
    guard let candidate, let current, let result = compareAppVersions(candidate, current) else { return false }
    return result == .orderedDescending
}

func expectedReleaseZipName(for version: String) -> String {
    "Tailbar-v\(version)-macos-arm64.zip"
}

func expectedReleaseSHA256Name(for version: String) -> String {
    expectedReleaseZipName(for: version) + ".sha256"
}

func parseTailbarLatestRelease(_ data: Data) throws -> TailbarGitHubRelease {
    let release = try JSONDecoder().decode(TailbarGitHubRelease.self, from: data)
    guard release.version != nil else {
        throw TailbarUpdateSupportError.invalidReleaseTag(release.tagName)
    }
    return release
}

func parseChecksumFile(_ text: String, expectedFileName: String) throws -> String {
    let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let fields = firstLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    guard fields.count >= 2 else {
        throw TailbarUpdateSupportError.invalidChecksum("expected '<sha256>  \(expectedFileName)'")
    }
    let digest = fields[0].lowercased()
    var fileName = fields[1]
    if fileName.hasPrefix("*") { fileName.removeFirst() }
    guard digest.count == 64, digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
        throw TailbarUpdateSupportError.invalidChecksum("digest is not a 64-character SHA-256 hex string")
    }
    guard fileName == expectedFileName else {
        throw TailbarUpdateSupportError.invalidChecksum("file name is \(fileName), expected \(expectedFileName)")
    }
    return digest
}
