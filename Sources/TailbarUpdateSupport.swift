import Darwin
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

enum TailbarRelaunchPolicy {
    /// The external relaunch watcher polls `kill -0` every 0.1 s for up to
    /// 10 s. It sends SIGTERM if the old app is still alive after 3 s and
    /// SIGKILL after 5 s, then opens the new app once the old PID is gone (or
    /// the 10 s wait expires).
    static let pollIntervalSeconds = "0.1"
    static let maxWaitTicks = 100
    static let terminateAtTick = 30
    static let killAtTick = 50
}

func shellSingleQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Builds the detached shell command used to relaunch Tailbar after an
/// in-app update. It waits for the old app PID (passed via `getpid()` by the
/// caller) to actually exit instead of relying on a fixed `sleep 1`, because
/// LaunchServices refuses to open a new instance while the old process is
/// still alive. If AppKit termination is unexpectedly blocked (for example by
/// a modal sheet), the watcher escalates to SIGTERM and then SIGKILL for that
/// exact PID before opening the new app. `open -n` is only a fallback.
func makeAppRelaunchShellCommand(
    oldPID: Int32,
    appBundlePath: String = TailbarUpdateConstants.appBundlePath
) -> String {
    let app = shellSingleQuoted(appBundlePath)
    let interval = TailbarRelaunchPolicy.pollIntervalSeconds
    let maxTicks = TailbarRelaunchPolicy.maxWaitTicks
    let termTick = TailbarRelaunchPolicy.terminateAtTick
    let killTick = TailbarRelaunchPolicy.killAtTick
    return """
    old_pid=\(oldPID)
    app=\(app)
    i=0
    term_sent=0
    kill_sent=0
    while [ "$i" -lt \(maxTicks) ] && /bin/kill -0 "$old_pid" 2>/dev/null; do
      if [ "$i" -eq \(termTick) ] && [ "$term_sent" -eq 0 ]; then
        /bin/kill -TERM "$old_pid" 2>/dev/null || true
        term_sent=1
      fi
      if [ "$i" -eq \(killTick) ] && [ "$kill_sent" -eq 0 ]; then
        /bin/kill -KILL "$old_pid" 2>/dev/null || true
        kill_sent=1
      fi
      /bin/sleep \(interval)
      i=$((i+1))
    done
    if ! /usr/bin/open -a "$app" >/dev/null 2>&1; then
      /usr/bin/open -n -a "$app" >/dev/null 2>&1 || true
    fi
    """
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

/// The root helper creates in-app backups by renaming the existing
/// `/Applications/Tailbar.app`, which may legitimately be owned by the console
/// user after a manual install. Root can remove those `backup-update-*`
/// directories; non-root callers only prune backups owned by themselves or
/// root, preserving the existing ownership guard outside root mode.
func shouldSkipInAppBackupPrune(ownerUID: UInt32, effectiveUID: UInt32) -> Bool {
    if effectiveUID == 0 { return false }
    return ownerUID != 0 && ownerUID != effectiveUID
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
        // A failed status whose target is not newer than the installed app is
        // stale (for example the old v0.10.2/v0.10.3 ownership failure left
        // behind after a manual install of v0.10.4). It must not keep
        // reappearing in Settings on every refresh. Failed statuses with a
        // newer target, or without a valid target/installed version to compare,
        // are still surfaced so fresh errors are never hidden.
        if let target = normalizedAppVersion(status.targetVersion),
           let installed = normalizedAppVersion(installedVersion),
           !isNewerAppVersion(target, than: installed) {
            return .ignore
        }
        return .failed(message.isEmpty ? "Update failed" : message)
    }
}

/// Helper startup cleanup decision for a persisted failed status. Only a
/// clearly stale failure (explicit target <= installed app version, no
/// recovery journal) may be reset to idle. A newer target is a real failed
/// attempt on the current version, a missing/invalid target is left alone
/// conservatively, and a retained journal (for example after an incomplete
/// rollback) always blocks cleanup so backups and recovery state are never
/// silently discarded.
func shouldClearStaleFailedUpdateStatus(
    phase: AppUpdatePhase,
    targetVersion: String?,
    currentAppVersion: String?,
    hasJournal: Bool
) -> Bool {
    guard phase == .failed, !hasJournal else { return false }
    guard let target = normalizedAppVersion(targetVersion),
          let current = normalizedAppVersion(currentAppVersion) else { return false }
    return !isNewerAppVersion(target, than: current)
}

// MARK: - Stale Tailbar.app process recovery after an update

struct TailbarAppProcess: Equatable {
    let pid: Int32
    let uid: UInt32
    let startedAt: TimeInterval
    let executablePath: String
}

struct TailbarStaleAppEvaluation: Equatable {
    let stale: [TailbarAppProcess]
    let currentAppRunning: Bool
}

/// Parses `LC_ALL=C /bin/ps -axo pid=,uid=,lstart=,comm=` output. `lstart`
/// is used instead of BSD `etimes` because macOS `ps` does not implement the
/// Linux `etimes` keyword. The command path is the remainder of the line so
/// paths containing spaces are preserved.
func parseTailbarProcessList(_ output: String, timeZone: TimeZone = .current) -> [TailbarAppProcess] {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"

    var result: [TailbarAppProcess] = []
    for rawLine in output.split(whereSeparator: \.isNewline) {
        let tokens = rawLine.split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 8,
              let pid = Int32(tokens[0]),
              let uid = UInt32(tokens[1]) else { continue }
        let startText = tokens[2...6].joined(separator: " ")
        guard let startDate = formatter.date(from: startText) else { continue }
        let executablePath = tokens[7...].joined(separator: " ")
        guard executablePath.hasPrefix("/") else { continue }
        result.append(TailbarAppProcess(pid: pid,
                                        uid: uid,
                                        startedAt: startDate.timeIntervalSince1970,
                                        executablePath: executablePath))
    }
    return result
}

func isTailbarAppExecutablePath(_ path: String) -> Bool {
    let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
    return normalized.hasSuffix("/Contents/MacOS/Tailbar")
}

/// Selects only running Tailbar.app GUI processes that belong to a stale
/// installation. The helper binary (`TailbarHelper`), xray, shells, the
/// caller's own PID and unrelated binaries are ignored. A process is fresh
/// only when it executes the current `/Applications/Tailbar.app` executable
/// and started at or after the persisted install timestamp; everything else
/// (started before the install from the moved/backup bundle, or started from a
/// different bundle path) is stale. This keeps the live v0.10.2 state safe:
/// an app started after `.installed` from the current bundle is never killed.
func selectStaleTailbarAppProcesses(
    processes: [TailbarAppProcess],
    currentAppExecutablePath: String,
    installedAt: TimeInterval,
    ownPID: Int32
) -> TailbarStaleAppEvaluation {
    let currentPath = URL(fileURLWithPath: currentAppExecutablePath).standardizedFileURL.path
    var stale: [TailbarAppProcess] = []
    var currentAppRunning = false
    for process in processes {
        guard process.pid > 1, process.pid != ownPID else { continue }
        guard isTailbarAppExecutablePath(process.executablePath) else { continue }
        let path = URL(fileURLWithPath: process.executablePath).standardizedFileURL.path
        if path == currentPath && process.startedAt >= installedAt {
            currentAppRunning = true
        } else {
            stale.append(process)
        }
    }
    return TailbarStaleAppEvaluation(stale: stale.sorted { $0.pid < $1.pid },
                                     currentAppRunning: currentAppRunning)
}

func shouldRunStaleAppRecoveryAfterStartup(status: AppUpdateStatus,
                                            currentAppVersion: String?) -> Bool {
    guard status.phase == .installed,
          let target = normalizedAppVersion(status.targetVersion),
          let current = normalizedAppVersion(currentAppVersion),
          target == current,
          let updatedAt = status.updatedAt,
          updatedAt > 0 else { return false }
    return true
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

// MARK: - Downloaded update ownership validation and normalization

enum UpdatePathEntryType: Equatable {
    case regularFile
    case directory
    case symlink
    case other
}

struct UpdatePathEntryInfo: Equatable {
    var type: UpdatePathEntryType
    var ownerUID: UInt32
    var groupGID: UInt32
    var mode: mode_t
}

/// Injectable filesystem operations for validating the extracted update tree.
/// Production uses real `lstat`/`chown`/`geteuid`; self-tests inject a simulated
/// root euid and an in-memory ownership map so root-mode checks are exercised
/// without root privileges or touching live files.
struct UpdateOwnershipEnvironment {
    var effectiveUID: () -> UInt32
    var entryInfo: (String) -> UpdatePathEntryInfo?
    var directoryEntries: (String) -> [String]?
    var setOwner: (String, UInt32, UInt32) -> Int32

    static let system = UpdateOwnershipEnvironment(
        effectiveUID: { UInt32(geteuid()) },
        entryInfo: { path in
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            return UpdatePathEntryInfo(
                type: updatePathEntryType(fromMode: info.st_mode),
                ownerUID: UInt32(info.st_uid),
                groupGID: UInt32(info.st_gid),
                mode: info.st_mode
            )
        },
        directoryEntries: { path in
            try? FileManager.default.contentsOfDirectory(atPath: path)
        },
        setOwner: { path, uid, gid in
            Darwin.chown(path, uid_t(uid), gid_t(gid))
        }
    )
}

enum UpdateOwnershipError: LocalizedError, Equatable {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

func updatePathEntryType(fromMode mode: mode_t) -> UpdatePathEntryType {
    switch mode & S_IFMT {
    case S_IFREG: return .regularFile
    case S_IFDIR: return .directory
    case S_IFLNK: return .symlink
    default: return .other
    }
}

func requireUpdateDirectoryNotSymlink(
    path: String,
    description: String,
    requireRootOwner: Bool = true,
    environment: UpdateOwnershipEnvironment = .system
) throws -> UpdatePathEntryInfo {
    guard let info = environment.entryInfo(path), info.type == .directory else {
        throw UpdateOwnershipError.failed("\(description) at \(path) is missing, not a directory, or a symbolic link")
    }
    if requireRootOwner, environment.effectiveUID() == 0, info.ownerUID != 0 {
        throw UpdateOwnershipError.failed("\(description) at \(path) is not owned by root")
    }
    return info
}

/// Validates the existing `/Applications/Tailbar.app` that an in-app update
/// is about to move to a backup path. A normal manual install (install.sh or
/// install-release.sh) creates the app bundle owned by the console user, not
/// root, and the root helper can still safely rename and replace that real
/// directory. Ownership is therefore not restricted to root here, but the
/// path must be the expected absolute Tailbar.app bundle path and `lstat` must
/// show a real directory (symlinks, files and missing paths are rejected).
/// Extracted, staged, helper, backup and journal paths keep the strict
/// root-owned checks via `requireUpdateDirectoryNotSymlink`/regular-file checks.
func requireExistingAppDirectoryNotSymlink(
    path: String,
    description: String = "Existing Tailbar.app",
    environment: UpdateOwnershipEnvironment = .system
) throws -> UpdatePathEntryInfo {
    guard (path as NSString).isAbsolutePath,
          (path as NSString).standardizingPath == path,
          (path as NSString).lastPathComponent == "Tailbar.app" else {
        throw UpdateOwnershipError.failed(
            "\(description) path at \(path) is not an expected absolute Tailbar.app bundle path"
        )
    }
    return try requireUpdateDirectoryNotSymlink(
        path: path,
        description: description,
        requireRootOwner: false,
        environment: environment
    )
}

func requireUpdateRegularFileNotSymlink(
    path: String,
    description: String,
    environment: UpdateOwnershipEnvironment = .system
) throws -> UpdatePathEntryInfo {
    guard let info = environment.entryInfo(path), info.type == .regularFile else {
        throw UpdateOwnershipError.failed("\(description) at \(path) is missing, not a regular file, or a symbolic link")
    }
    if environment.effectiveUID() == 0, info.ownerUID != 0 {
        throw UpdateOwnershipError.failed("\(description) at \(path) is not owned by root")
    }
    return info
}

struct UpdateTreeNormalizationResult: Equatable {
    let entryCount: Int
    let ownershipChangeCount: Int
    let ownershipChanges: [String]
}

/// Recursively validates and (when running with euid 0) normalizes ownership
/// of an archive-extracted tree to root:wheel (uid 0, gid 0).
///
/// The tree is inspected with `lstat` without following symlinks. The complete
/// tree is preflighted before any ownership is changed: symlinks, special
/// files and invalid directory entry names are rejected. Only regular files
/// and directories are allowed. Modes and file contents are never modified;
/// executable bits are preserved. When `effectiveUID != 0` the same structural
/// checks run and ownership is left untouched.
func normalizeExtractedUpdateTree(
    rootPath: String,
    description: String,
    environment: UpdateOwnershipEnvironment = .system
) throws -> UpdateTreeNormalizationResult {
    var entries: [UpdatePathEntryInfo] = []
    var paths: [String] = []

    func childPath(_ parent: String, _ name: String) -> String {
        parent.hasSuffix("/") ? parent + name : parent + "/" + name
    }

    func preflight(_ path: String, isRoot: Bool) throws {
        guard let info = environment.entryInfo(path) else {
            if isRoot {
                throw UpdateOwnershipError.failed("\(description) at \(path) is missing or could not be inspected")
            }
            throw UpdateOwnershipError.failed("Could not inspect \(description) entry at \(path)")
        }
        switch info.type {
        case .symlink:
            throw UpdateOwnershipError.failed(
                "\(description) contains a symbolic link at \(path); refusing to follow or install it"
            )
        case .other:
            throw UpdateOwnershipError.failed(
                "\(description) contains an unsupported special file at \(path); refusing to install it"
            )
        case .regularFile:
            if isRoot {
                throw UpdateOwnershipError.failed(
                    "\(description) at \(path) is missing, not a directory, or a symbolic link"
                )
            }
        case .directory:
            break
        }
        entries.append(info)
        paths.append(path)
        guard info.type == .directory else { return }
        guard let names = environment.directoryEntries(path) else {
            throw UpdateOwnershipError.failed("Could not list \(description) directory at \(path)")
        }
        for name in names.sorted() {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
                throw UpdateOwnershipError.failed("\(description) contains an invalid directory entry name at \(path)")
            }
            try preflight(childPath(path, name), isRoot: false)
        }
    }

    try preflight(rootPath, isRoot: true)

    var ownershipChanges: [String] = []
    if environment.effectiveUID() == 0 {
        for (index, path) in paths.enumerated() {
            let info = entries[index]
            guard info.ownerUID != 0 || info.groupGID != 0 else { continue }
            if environment.setOwner(path, 0, 0) != 0 {
                let detail = String(cString: strerror(errno))
                throw UpdateOwnershipError.failed("Could not set root ownership on \(path): \(detail)")
            }
            ownershipChanges.append(path)
        }
        for path in paths {
            guard let info = environment.entryInfo(path) else {
                throw UpdateOwnershipError.failed(
                    "Could not verify \(description) entry at \(path) after ownership normalization"
                )
            }
            if info.ownerUID != 0 || info.groupGID != 0 {
                throw UpdateOwnershipError.failed(
                    "\(description) entry at \(path) is not owned by root after ownership normalization"
                )
            }
        }
    }
    return UpdateTreeNormalizationResult(entryCount: paths.count,
                                         ownershipChangeCount: ownershipChanges.count,
                                         ownershipChanges: ownershipChanges)
}
