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
    static let helperDaemonLabel = "app.tailbar.helperd"
    static let appBundleIdentifier = "app.tailbar.menubar"
    static let helperBinaryIdentifier = "app.tailbar.helper"
    static let xrayBinaryIdentifier = "app.tailbar.xray"
    static let maxArchiveBytes: Int64 = 200 * 1024 * 1024
    static let maxMetadataBytes: Int64 = 1 * 1024 * 1024
    static let maxInAppBackups = 2
    static let inAppBackupInfix = ".backup-update-"
    static let updatePollDeadlineSeconds: TimeInterval = 1800
    static let helperUnreachableTimeoutSeconds: TimeInterval = 120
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


// MARK: - Update transaction journal and recovery classification

struct UpdateTransactionRecord: Codable, Equatable {
    var destinationPath: String
    var backupPath: String?
    var existedBefore: Bool
}

/// Durable manifest written before an in-app update changes any installed
/// file. It lets a restarted helper finish `.restartingHelper` or roll back an
/// interrupted install instead of silently leaving a mixed installation.
struct UpdateTransactionJournal: Codable, Equatable {
    var schemaVersion: Int
    var targetVersion: String
    var workDir: String
    var backupAppPath: String?
    var appExistedBefore: Bool
    var helperBackups: [UpdateTransactionRecord]
    var plistPath: String
    var plistChanged: Bool
    var phase: AppUpdatePhase
    var startedAt: TimeInterval
}

enum UpdateRecoveryDecision: Equatable {
    case none
    case interrupted(String)
    case recoverFromJournal
    case finalizeInstalled
    case rollbackRestarting(String)
}

func classifyUpdateRecovery(
    phase: AppUpdatePhase,
    targetVersion: String?,
    currentAppVersion: String?,
    requiredFilesPresent: Bool,
    hasJournal: Bool
) -> UpdateRecoveryDecision {
    switch phase {
    case .idle, .installed, .failed:
        return .none
    case .checking, .downloading, .verifying, .installing:
        if hasJournal { return .recoverFromJournal }
        return .interrupted("Update was interrupted before completion")
    case .restartingHelper:
        let target = normalizedAppVersion(targetVersion)
        let current = normalizedAppVersion(currentAppVersion)
        if let target, let current, target == current, requiredFilesPresent {
            return .finalizeInstalled
        }
        if let target, let current, target != current {
            return .rollbackRestarting("installed Tailbar.app version \(current) does not match target v\(target) after helper restart")
        }
        if target == nil || normalizedAppVersion(targetVersion) == nil {
            return .rollbackRestarting("update target version is missing after helper restart")
        }
        if current == nil {
            return .rollbackRestarting("could not read the installed Tailbar.app version after helper restart")
        }
        return .rollbackRestarting("installed helper files are incomplete after helper restart")
    }
}

func updateStateDirectoryPath(forStatusPath statusPath: String) -> String {
    (statusPath as NSString).deletingLastPathComponent
}

func updateJournalPath(forStatusPath statusPath: String) -> String {
    updateStateDirectoryPath(forStatusPath: statusPath) + "/journal.json"
}

// MARK: - In-app backup retention and stale work directories

func inAppBackupPrefix(appName: String) -> String {
    appName + TailbarUpdateConstants.inAppBackupInfix
}

func makeInAppBackupAppPath(appBundlePath: String, timestamp: String, token: String) -> String {
    let parent = (appBundlePath as NSString).deletingLastPathComponent
    let appName = (appBundlePath as NSString).lastPathComponent
    return parent + "/" + appName + TailbarUpdateConstants.inAppBackupInfix + timestamp + "-" + token
}

func inAppBackupPruneCandidates(existingNames: [String],
                                appName: String,
                                keeping: Int = TailbarUpdateConstants.maxInAppBackups) -> [String] {
    let prefix = inAppBackupPrefix(appName: appName)
    let matching = existingNames.filter { name in
        guard name.hasPrefix(prefix), name.count > prefix.count else { return false }
        let suffix = String(name.dropFirst(prefix.count))
        return !suffix.contains("/") && !suffix.isEmpty
    }.sorted()
    let keepCount = max(0, keeping)
    guard matching.count > keepCount else { return [] }
    let kept = Set(matching.suffix(keepCount))
    return matching.filter { !kept.contains($0) }
}

func staleWorkDirectoryNames(existingNames: [String], excluding: String? = nil) -> [String] {
    existingNames.filter { name in
        name.hasPrefix("work-") && name != excluding && !name.contains("/")
    }.sorted()
}

// MARK: - Code signature identity checks

struct CodeSignatureInfo: Equatable {
    var identifier: String?
    var teamIdentifier: String?
    var authorities: [String]
    var isAdHoc: Bool
}

enum CodeSignatureIdentityError: LocalizedError, Equatable {
    case wrongIdentifier(component: String, expected: String, actual: String?)
    case inconsistentTeamIdentifier(String)
    case inconsistentAuthority(String)

    var errorDescription: String? {
        switch self {
        case .wrongIdentifier(let component, let expected, let actual):
            return "\(component) identifier is \(actual ?? "missing"), expected \(expected)"
        case .inconsistentTeamIdentifier(let detail):
            return "Code signature TeamIdentifier mismatch: \(detail)"
        case .inconsistentAuthority(let detail):
            return "Code signature authority mismatch: \(detail)"
        }
    }
}

func parseCodesignDetails(_ output: String) -> CodeSignatureInfo {
    var identifier: String?
    var teamIdentifier: String?
    var authorities: [String] = []
    var isAdHoc = false
    for rawLine in output.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("Identifier=") {
            identifier = String(line.dropFirst("Identifier=".count))
        } else if line.hasPrefix("TeamIdentifier=") {
            let value = String(line.dropFirst("TeamIdentifier=".count))
            teamIdentifier = (value == "not set" || value.isEmpty) ? nil : value
        } else if line.hasPrefix("Authority=") {
            authorities.append(String(line.dropFirst("Authority=".count)))
        } else if line == "Signature=adhoc" {
            isAdHoc = true
        }
    }
    return CodeSignatureInfo(identifier: identifier,
                             teamIdentifier: teamIdentifier,
                             authorities: authorities,
                             isAdHoc: isAdHoc)
}

func validateCodeSignatureIdentities(app: CodeSignatureInfo,
                                     helper: CodeSignatureInfo,
                                     xray: CodeSignatureInfo) throws {
    let checks: [(String, CodeSignatureInfo, String)] = [
        ("Tailbar.app", app, TailbarUpdateConstants.appBundleIdentifier),
        ("TailbarHelper", helper, TailbarUpdateConstants.helperBinaryIdentifier),
        ("xray", xray, TailbarUpdateConstants.xrayBinaryIdentifier),
    ]
    for (component, info, expected) in checks {
        guard info.identifier == expected else {
            throw CodeSignatureIdentityError.wrongIdentifier(
                component: component,
                expected: expected,
                actual: info.identifier
            )
        }
    }

    let infos = [app, helper, xray]
    if infos.allSatisfy({ $0.isAdHoc && $0.authorities.isEmpty }) {
        return
    }

    let teams = infos.map { ($0.teamIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    let hasTeam = teams.first.map { !$0.isEmpty } ?? false
    let allSameTeam = hasTeam && teams.allSatisfy { $0 == teams[0] }
    guard allSameTeam else {
        throw CodeSignatureIdentityError.inconsistentTeamIdentifier(
            "Tailbar.app/helper/xray TeamIdentifier values are \(infos.map { $0.teamIdentifier ?? "not set" }.joined(separator: ", "))"
        )
    }
    guard infos.allSatisfy({ !$0.authorities.isEmpty }) else {
        throw CodeSignatureIdentityError.inconsistentAuthority(
            "not all signed components carry a certificate authority"
        )
    }
    let isDeveloperID = infos.map { info in
        info.authorities.contains { $0.hasPrefix("Developer ID Application:") }
    }
    if isDeveloperID.contains(true) && !isDeveloperID.allSatisfy({ $0 }) {
        throw CodeSignatureIdentityError.inconsistentAuthority(
            "Developer ID authority is not consistent across Tailbar.app, TailbarHelper and xray"
        )
    }
}

// MARK: - App update status adoption

enum AppUpdateSyncAction: Equatable {
    case ignore
    case adoptActive(phase: AppUpdatePhase, targetVersion: String?, message: String?)
    case installedCurrent(targetVersion: String?)
    case installedNeedsRelaunch(targetVersion: String)
    case failed(String)
}

func classifyAppUpdateStatus(_ status: AppUpdateStatus, installedVersion: String) -> AppUpdateSyncAction {
    switch status.phase {
    case .idle:
        return .ignore
    case .checking, .downloading, .verifying, .installing, .restartingHelper:
        return .adoptActive(phase: status.phase,
                            targetVersion: status.targetVersion,
                            message: status.message)
    case .installed:
        let target = normalizedAppVersion(status.targetVersion)
        let installed = normalizedAppVersion(installedVersion)
        if let target, let installed {
            if target == installed { return .installedCurrent(targetVersion: target) }
            if isNewerAppVersion(target, than: installed) {
                return .installedNeedsRelaunch(targetVersion: target)
            }
            return .installedCurrent(targetVersion: installed)
        }
        return .installedCurrent(targetVersion: target)
    case .failed:
        let message = status.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .failed(message.isEmpty ? "Update failed" : message)
    }
}

// MARK: - Helper bundle install planning

enum HelperBundleArea: String, Equatable {
    case helperTools
    case helperResources
}

enum HelperBundleEntryKind: Equatable {
    case regularFile
    case directory
    case symlink
    case other
}

struct HelperBundleEntry: Equatable {
    let area: HelperBundleArea
    let relativePath: String
    let kind: HelperBundleEntryKind
    let isExecutable: Bool
}

struct HelperInstallPlanItem: Equatable {
    let sourceRelativePath: String
    let destinationPath: String
    let isExecutable: Bool
}

enum HelperInstallPlanError: LocalizedError, Equatable {
    case unsafePath(String)
    case symlinkNotAllowed(String)
    case unsupportedEntry(String)
    case requiredFileMissing(String)
    case requiredFileNotExecutable(String)
    case duplicateDestination(String)

    var errorDescription: String? {
        switch self {
        case .unsafePath(let path):
            return "Helper bundle contains an unsafe relative path: \(path)"
        case .symlinkNotAllowed(let path):
            return "Helper bundle contains a symbolic link: \(path)"
        case .unsupportedEntry(let path):
            return "Helper bundle contains an unsupported file type: \(path)"
        case .requiredFileMissing(let path):
            return "Helper bundle is missing required file \(path)"
        case .requiredFileNotExecutable(let path):
            return "Helper bundle required executable is not executable: \(path)"
        case .duplicateDestination(let path):
            return "Helper bundle maps more than one file to \(path)"
        }
    }
}

func isSafeHelperRelativePath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/") else { return false }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !components.isEmpty else { return false }
    for component in components {
        if component.isEmpty || component == "." || component == ".." { return false }
        if component.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
    }
    return true
}

func helperBundleRequiredFiles() -> [String] {
    [
        "Contents/Library/HelperTools/TailbarHelper",
        "Contents/Library/HelperTools/xray",
        "Contents/Library/HelperTools/geoip.dat",
        "Contents/Library/HelperTools/geosite.dat",
        "Contents/Resources/Helper/tailscaled-wrapper.sh",
        "Contents/Resources/Helper/tailscale-watchdog.sh",
        "Contents/Resources/Helper/app.tailbar.helperd.plist",
    ]
}

func helperBundleRequiredExecutables() -> Set<String> {
    [
        "Contents/Library/HelperTools/TailbarHelper",
        "Contents/Library/HelperTools/xray",
        "Contents/Resources/Helper/tailscaled-wrapper.sh",
        "Contents/Resources/Helper/tailscale-watchdog.sh",
    ]
}

func planHelperInstall(entries: [HelperBundleEntry],
                       helperDirectoryPath: String,
                       helperPlistPath: String) throws -> [HelperInstallPlanItem] {
    let helperRoot = helperDirectoryPath.hasSuffix("/")
        ? String(helperDirectoryPath.dropLast())
        : helperDirectoryPath
    let required = helperBundleRequiredFiles()
    let requiredExecutables = helperBundleRequiredExecutables()
    var foundRequired = Set<String>()
    var seenDestinations = Set<String>()
    var items: [HelperInstallPlanItem] = []

    let sortedEntries = entries.sorted {
        if $0.area == $1.area { return $0.relativePath < $1.relativePath }
        return $0.area.rawValue < $1.area.rawValue
    }

    for entry in sortedEntries {
        let display = (entry.area == .helperTools
            ? "Contents/Library/HelperTools/"
            : "Contents/Resources/Helper/") + entry.relativePath
        guard isSafeHelperRelativePath(entry.relativePath) else {
            throw HelperInstallPlanError.unsafePath(display)
        }
        switch entry.kind {
        case .symlink:
            throw HelperInstallPlanError.symlinkNotAllowed(display)
        case .directory:
            continue
        case .other:
            throw HelperInstallPlanError.unsupportedEntry(display)
        case .regularFile:
            break
        }

        let destination: String
        switch entry.area {
        case .helperTools:
            destination = helperRoot + "/" + entry.relativePath
        case .helperResources:
            if entry.relativePath == "app.tailbar.helperd.plist" {
                destination = helperPlistPath
            } else {
                destination = helperRoot + "/Resources/" + entry.relativePath
            }
        }
        if required.contains(display) {
            if requiredExecutables.contains(display) && !entry.isExecutable {
                throw HelperInstallPlanError.requiredFileNotExecutable(display)
            }
            foundRequired.insert(display)
        }
        guard seenDestinations.insert(destination).inserted else {
            throw HelperInstallPlanError.duplicateDestination(destination)
        }
        items.append(HelperInstallPlanItem(sourceRelativePath: display,
                                           destinationPath: destination,
                                           isExecutable: entry.isExecutable))
    }

    for requiredPath in required where !foundRequired.contains(requiredPath) {
        throw HelperInstallPlanError.requiredFileMissing(requiredPath)
    }
    return items.sorted { $0.destinationPath < $1.destinationPath }
}
