import Darwin
import Foundation

enum HelperUpdateError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

/// Passwordless in-app updates: Tailbar.app asks the root helper to fetch the
/// latest official release from the pinned GitHub repository, verify its
/// SHA-256 checksum, code signature integrity/identities and property lists,
/// then install Tailbar.app and the helper's own runtime files. File changes
/// are journaled and backed up before mutation so a crash/restart can finish
/// or roll back the transaction. The helper restarts itself (and reloads its
/// LaunchDaemon plist if that file changed) while the app waits for the new
/// helper to report `.installed` and then relaunches.
final class HelperUpdater {
    typealias Log = (String) -> Void

    private let appBundlePath: String
    private let helperDirectoryPath: String
    private let helperPlistPath: String
    private let statusPath: String
    private let journalPath: String
    private let log: Log
    private let onRestartRequested: (_ reloadPlist: Bool) -> Void
    private let reloadLaunchdPlist: (_ plistPath: String, _ waitForCurrentProcessExit: Bool) -> Void
    private let recoveryEnvironment: HelperStaleAppRecoveryEnvironment
    private let ownershipEnvironment: UpdateOwnershipEnvironment
    private let stateQueue = DispatchQueue(label: "app.tailbar.helper.update-state")
    private let workQueue = DispatchQueue(label: "app.tailbar.helper.update-work", qos: .utility)
    private var status: AppUpdateStatus
    private var updating = false

    init(
        appBundlePath: String = TailbarUpdateConstants.appBundlePath,
        helperDirectoryPath: String = TailbarUpdateConstants.helperDirectoryPath,
        helperPlistPath: String = TailbarUpdateConstants.helperPlistPath,
        statusPath: String = TailbarUpdateConstants.updateStatusPath,
        log: @escaping Log,
        onRestartRequested: @escaping (_ reloadPlist: Bool) -> Void,
        reloadLaunchdPlist: @escaping (_ plistPath: String, _ waitForCurrentProcessExit: Bool) -> Void = HelperLaunchdPlistReload.schedule,
        recoveryEnvironment: HelperStaleAppRecoveryEnvironment = HelperStaleAppRecoveryEnvironment(),
        ownershipEnvironment: UpdateOwnershipEnvironment = .system
    ) {
        self.appBundlePath = appBundlePath
        self.helperDirectoryPath = helperDirectoryPath
        self.helperPlistPath = helperPlistPath
        self.statusPath = statusPath
        self.journalPath = updateJournalPath(forStatusPath: statusPath)
        self.log = log
        self.onRestartRequested = onRestartRequested
        self.reloadLaunchdPlist = reloadLaunchdPlist
        self.recoveryEnvironment = recoveryEnvironment
        self.ownershipEnvironment = ownershipEnvironment
        self.status = AppUpdateStatus(phase: .idle, updatedAt: Date().timeIntervalSince1970)

        if let data = FileManager.default.contents(atPath: statusPath),
           let loaded = try? JSONDecoder().decode(AppUpdateStatus.self, from: data) {
            self.status = loaded
        }
        recoverOnStartup()
        scheduleStaleAppRecoveryAfterStartup()
    }

    // MARK: - Stale Tailbar.app recovery after update

    /// When the helper starts with an `.installed` status whose target matches
    /// the currently installed `/Applications/Tailbar.app`, an old app
    /// process may have survived the update (for example a v0.10.2 app whose
    /// `NSApp.terminate` was blocked by a modal Settings sheet). Wait a short
    /// grace period so the normal new-app relaunch can finish, then let
    /// `runStaleAppRecovery` terminate only stale processes and open the new
    /// app once in the console user's GUI session.
    private func scheduleStaleAppRecoveryAfterStartup() {
        let snapshot = stateQueue.sync { status }
        guard shouldRunStaleAppRecoveryAfterStartup(
            status: snapshot,
            currentAppVersion: readBundleVersion(at: appBundlePath)
        ), let installedAt = snapshot.updatedAt else { return }
        let delay = recoveryEnvironment.startupDelay
        workQueue.asyncAfter(deadline: .now() + max(0, delay)) { [weak self] in
            self?.runStaleAppRecovery(installedAt: installedAt)
        }
    }

    /// Idempotent: if no stale app process exists (or the current app is
    /// already running), nothing is killed or launched. Status is left
    /// `.installed` even when no console user is available or `open` fails;
    /// failures are only logged so the helper remains healthy.
    func runStaleAppRecovery(installedAt: TimeInterval) {
        let env = recoveryEnvironment
        let currentPath = appBundlePath + "/Contents/MacOS/Tailbar"
        let initial = selectStaleTailbarAppProcesses(
            processes: env.listProcesses(),
            currentAppExecutablePath: currentPath,
            installedAt: installedAt,
            ownPID: getpid()
        )
        guard !initial.stale.isEmpty else {
            if initial.currentAppRunning {
                log("update: stale-app recovery: current Tailbar.app is already running; nothing to do")
            } else {
                log("update: stale-app recovery: no stale Tailbar process found; nothing to do")
            }
            return
        }

        for process in initial.stale {
            log("update: stale-app recovery: terminating stale Tailbar pid \(process.pid) (path \(process.executablePath))")
            env.sendSignal(process.pid, SIGTERM)
        }
        waitForStaleProcessExit(pids: initial.stale.map(\.pid),
                                timeout: env.terminationGrace,
                                env: env)
        let afterTerm = initial.stale.filter { env.isProcessAlive($0.pid) }
        for process in afterTerm {
            log("update: stale-app recovery: stale Tailbar pid \(process.pid) still alive after SIGTERM; sending SIGKILL")
            env.sendSignal(process.pid, SIGKILL)
        }
        if !afterTerm.isEmpty {
            waitForStaleProcessExit(pids: afterTerm.map(\.pid),
                                    timeout: env.killGrace,
                                    env: env)
            for process in afterTerm where env.isProcessAlive(process.pid) {
                log("update: stale-app recovery: stale Tailbar pid \(process.pid) is still present after SIGKILL")
            }
        }

        let after = selectStaleTailbarAppProcesses(
            processes: env.listProcesses(),
            currentAppExecutablePath: currentPath,
            installedAt: installedAt,
            ownPID: getpid()
        )
        if after.currentAppRunning {
            log("update: stale-app recovery: current Tailbar.app is already running; skipping launch")
            return
        }
        if after.stale.contains(where: { env.isProcessAlive($0.pid) }) {
            log("update: stale-app recovery: a stale Tailbar process is still alive; skipping launch")
            return
        }
        guard let consoleUID = env.consoleUserUID() else {
            log("update: stale-app recovery: no console GUI user available; skipping launch of \(appBundlePath)")
            return
        }
        if env.launchApp(appBundlePath, consoleUID) {
            log("update: stale-app recovery: launched Tailbar.app in console user session (uid \(consoleUID))")
        } else {
            log("update: stale-app recovery: failed to launch Tailbar.app as console user uid \(consoleUID)")
        }
    }

    private func waitForStaleProcessExit(pids: [Int32],
                                         timeout: TimeInterval,
                                         env: HelperStaleAppRecoveryEnvironment) {
        guard timeout > 0, !pids.isEmpty else { return }
        let interval = 0.1
        var waited = 0.0
        while waited < timeout {
            if !pids.contains(where: { env.isProcessAlive($0) }) { return }
            env.sleep(interval)
            waited += interval
        }
    }

    // MARK: - Startup recovery / cleanup

    private func recoverOnStartup() {
        let journal = readJournal()
        let currentVersion = readBundleVersion(at: appBundlePath)
        let filesPresent: Bool
        if let journal {
            filesPresent = installedFilesPresent(journal)
        } else {
            filesPresent = defaultCoreHelperFilesPresent()
        }
        let decision = classifyUpdateRecovery(
            phase: status.phase,
            targetVersion: status.targetVersion,
            currentAppVersion: currentVersion,
            requiredFilesPresent: filesPresent,
            hasJournal: journal != nil
        )
        switch decision {
        case .none:
            let hasJournalFile = journal != nil || lstatInfo(journalPath) != nil
            if shouldClearStaleFailedUpdateStatus(
                phase: status.phase,
                targetVersion: status.targetVersion,
                currentAppVersion: currentVersion,
                hasJournal: hasJournalFile
            ), let target = normalizedAppVersion(status.targetVersion),
               let current = normalizedAppVersion(currentVersion) {
                log("update: cleared stale failed status for v\(target) (installed v\(current))")
                status = AppUpdateStatus(phase: .idle,
                                         targetVersion: nil,
                                         message: nil,
                                         error: nil,
                                         updatedAt: Date().timeIntervalSince1970)
                persistLocked(status)
            }
        case .interrupted(let message):
            log("update: \(message); marking status failed")
            status.phase = .failed
            status.message = "Update failed"
            status.error = message
            status.updatedAt = Date().timeIntervalSince1970
            persistLocked(status)
        case .recoverFromJournal:
            guard let journal else {
                status.phase = .failed
                status.message = "Update failed"
                status.error = "Update was interrupted before completion"
                status.updatedAt = Date().timeIntervalSince1970
                persistLocked(status)
                break
            }
            log("update: recovering interrupted update to v\(journal.targetVersion) from journal")
            let errors = rollbackFromJournal(journal)
            status.phase = .failed
            status.message = "Update failed"
            if errors.isEmpty {
                clearJournalAndWorkDir(journal)
                status.error = "Update was interrupted before completion; previous files were restored"
                log("update: recovery rolled back interrupted update")
            } else {
                let details = errors.joined(separator: "; ")
                log("update: recovery rollback errors: \(details)")
                status.error = "Update was interrupted and rollback is incomplete: \(details). Backups kept in \(journal.workDir)"
            }
            status.updatedAt = Date().timeIntervalSince1970
            persistLocked(status)
        case .finalizeInstalled:
            if let journal {
                if journal.plistChanged {
                    log("update: LaunchDaemon plist changed; scheduling launchd reload after recovery")
                    reloadLaunchdPlist(journal.plistPath, false)
                }
                clearJournalAndWorkDir(journal)
                pruneInAppBackups()
            }
            let target = status.targetVersion ?? journal?.targetVersion
            status.phase = .installed
            status.message = "Installed Tailbar v\(target ?? "?")"
            status.error = nil
            status.updatedAt = Date().timeIntervalSince1970
            persistLocked(status)
            log("update: finalized installed v\(target ?? "?") after helper restart")
        case .rollbackRestarting(let reason):
            log("update: restartingHelper verification failed: \(reason)")
            if let journal {
                let errors = rollbackFromJournal(journal)
                status.phase = .failed
                status.message = "Update failed"
                if errors.isEmpty {
                    clearJournalAndWorkDir(journal)
                    status.error = "Update verification failed after helper restart (\(reason)); previous installation restored"
                } else {
                    let details = errors.joined(separator: "; ")
                    log("update: rollback errors after restart: \(details)")
                    status.error = "Update verification failed after helper restart (\(reason)) and rollback is incomplete: \(details). Backups kept in \(journal.workDir)"
                }
            } else {
                status.phase = .failed
                status.message = "Update failed"
                status.error = "Update verification failed after helper restart (\(reason)); no update journal was found for automatic rollback"
            }
            status.updatedAt = Date().timeIntervalSince1970
            persistLocked(status)
        }

        let retainedJournal = readJournal()
        cleanupStaleWorkDirectories(excluding: retainedJournal?.workDir)
        if let retainedJournal {
            log("update: recovery journal retained for manual recovery; backups remain in \(retainedJournal.workDir)")
        } else {
            pruneInAppBackups()
        }
    }

    private func installedFilesPresent(_ journal: UpdateTransactionJournal) -> Bool {
        guard !journal.helperBackups.isEmpty else { return false }
        for record in journal.helperBackups {
            guard let info = lstatInfo(record.destinationPath),
                  (info.st_mode & S_IFMT) == S_IFREG else { return false }
        }
        return true
    }

    private func defaultCoreHelperFilesPresent() -> Bool {
        let paths = [
            helperDirectoryPath + "/TailbarHelper",
            helperDirectoryPath + "/xray",
            helperDirectoryPath + "/geoip.dat",
            helperDirectoryPath + "/geosite.dat",
            helperDirectoryPath + "/Resources/tailscaled-wrapper.sh",
            helperDirectoryPath + "/Resources/tailscale-watchdog.sh",
            helperPlistPath,
        ]
        for path in paths {
            guard let info = lstatInfo(path), (info.st_mode & S_IFMT) == S_IFREG else { return false }
        }
        return true
    }

    // MARK: - IPC requests

    func handleRequest(_ request: XrayHelperRequest) -> XrayHelperResponse? {
        switch request.action {
        case .installUpdate, .updateStatus:
            break
        default:
            return nil
        }
        guard request.version == XrayHelperConstants.protocolVersion else {
            return .failure(
                id: request.id,
                code: .unsupportedVersion,
                message: "unsupported protocol version \(request.version); expected \(XrayHelperConstants.protocolVersion)"
            )
        }
        switch request.action {
        case .installUpdate:
            return startUpdate(requestID: request.id)
        case .updateStatus:
            return .updateSuccess(id: request.id, updateStatus: snapshotStatus())
        default:
            return nil
        }
    }

    private func startUpdate(requestID: String?) -> XrayHelperResponse {
        if readJournal() != nil {
            return .failure(
                id: requestID,
                code: .validationFailed,
                message: "A previous update left recovery backups; restore them or remove \(journalPath) before retrying"
            )
        }
        var started = false
        var snapshot = AppUpdateStatus()
        stateQueue.sync {
            if updating || status.phase.isActive {
                snapshot = status
                return
            }
            updating = true
            status = AppUpdateStatus(
                phase: .checking,
                message: "Checking GitHub for the latest release…",
                updatedAt: Date().timeIntervalSince1970
            )
            persistLocked(status)
            snapshot = status
            started = true
        }
        guard started else {
            return .failure(
                id: requestID,
                code: .validationFailed,
                message: "A Tailbar update is already in progress"
            )
        }
        log("update: requested")
        workQueue.async { [weak self] in self?.runUpdate() }
        return .updateSuccess(id: requestID, updateStatus: snapshot)
    }

    private func snapshotStatus() -> AppUpdateStatus {
        stateQueue.sync { status }
    }

    @discardableResult
    private func mutateStatus(_ body: (inout AppUpdateStatus) -> Void) -> AppUpdateStatus {
        stateQueue.sync {
            body(&status)
            status.updatedAt = Date().timeIntervalSince1970
            persistLocked(status)
            return status
        }
    }

    private func persistLocked(_ value: AppUpdateStatus) {
        do {
            let data = try JSONEncoder().encode(value)
            try writeDurableData(data, toPath: statusPath, permissions: 0o600)
        } catch {
            log("update: could not persist status: \(error.localizedDescription)")
        }
    }

    private func readJournal() -> UpdateTransactionJournal? {
        guard let data = FileManager.default.contents(atPath: journalPath) else { return nil }
        do {
            return try JSONDecoder().decode(UpdateTransactionJournal.self, from: data)
        } catch {
            log("update: could not decode recovery journal \(journalPath): \(error.localizedDescription)")
            return nil
        }
    }

    private func writeJournal(_ journal: UpdateTransactionJournal) throws {
        let data = try JSONEncoder().encode(journal)
        try writeDurableData(data, toPath: journalPath, permissions: 0o600)
    }

    // MARK: - Durable file helpers

    private func writeDurableData(_ data: Data, toPath path: String, permissions: mode_t) throws {
        let fm = FileManager.default
        let directory = (path as NSString).deletingLastPathComponent
        try ensureDirectory(directory, mode: 0o700, enforceExistingMode: true)
        let tempPath = directory + "/." + (path as NSString).lastPathComponent
            + ".tmp-" + UUID().uuidString
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, permissions)
        guard fd >= 0 else {
            throw HelperUpdateError.failed("Could not create \(tempPath): \(String(cString: strerror(errno)))")
        }
        var writeError: Error?
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                if written < 0 && errno == EINTR { continue }
                writeError = HelperUpdateError.failed(
                    "Could not write \(tempPath): \(String(cString: strerror(errno)))"
                )
                return
            }
        }
        if writeError == nil && fsync(fd) != 0 {
            writeError = HelperUpdateError.failed(
                "Could not fsync \(tempPath): \(String(cString: strerror(errno)))"
            )
        }
        let closeResult = close(fd)
        if writeError == nil && closeResult != 0 {
            writeError = HelperUpdateError.failed(
                "Could not close \(tempPath): \(String(cString: strerror(errno)))"
            )
        }
        if let writeError {
            try? fm.removeItem(atPath: tempPath)
            throw writeError
        }
        if geteuid() == 0, Darwin.chown(tempPath, 0, 0) != 0 {
            let message = String(cString: strerror(errno))
            try? fm.removeItem(atPath: tempPath)
            throw HelperUpdateError.failed("Could not set ownership on \(tempPath): \(message)")
        }
        if Darwin.chmod(tempPath, permissions) != 0 {
            let message = String(cString: strerror(errno))
            try? fm.removeItem(atPath: tempPath)
            throw HelperUpdateError.failed("Could not set permissions on \(tempPath): \(message)")
        }
        if Darwin.rename(tempPath, path) != 0 {
            let message = String(cString: strerror(errno))
            try? fm.removeItem(atPath: tempPath)
            throw HelperUpdateError.failed("Could not replace \(path): \(message)")
        }
        fsyncDirectoryBestEffort(directory)
    }

    private func fsyncDirectoryBestEffort(_ path: String) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return }
        _ = fsync(fd)
        close(fd)
    }

    private func fsyncFileStrict(_ path: String) throws {
        let fd = open(path, O_RDWR)
        guard fd >= 0 else {
            throw HelperUpdateError.failed("Could not open \(path) for fsync: \(String(cString: strerror(errno)))")
        }
        let syncResult = fsync(fd)
        let syncErrno = errno
        let closeResult = close(fd)
        if syncResult != 0 {
            throw HelperUpdateError.failed("Could not fsync \(path): \(String(cString: strerror(syncErrno)))")
        }
        if closeResult != 0 {
            throw HelperUpdateError.failed("Could not close \(path): \(String(cString: strerror(errno)))")
        }
    }

    private func ensureDirectory(_ path: String, mode: mode_t, enforceExistingMode: Bool) throws {
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw HelperUpdateError.failed("\(path) is not a directory (or is a symbolic link)")
            }
            if enforceExistingMode {
                if geteuid() == 0, Darwin.chown(path, 0, 0) != 0 {
                    throw HelperUpdateError.failed("Could not set ownership on \(path): \(String(cString: strerror(errno)))")
                }
                if Darwin.chmod(path, mode) != 0 {
                    throw HelperUpdateError.failed("Could not set permissions on \(path): \(String(cString: strerror(errno)))")
                }
            }
            return
        }
        guard errno == ENOENT else {
            throw HelperUpdateError.failed("Could not inspect \(path): \(String(cString: strerror(errno)))")
        }
        if path == "/" {
            throw HelperUpdateError.failed("Root directory is missing")
        }
        let parent = (path as NSString).deletingLastPathComponent
        if parent != path { try ensureDirectory(parent, mode: 0o755, enforceExistingMode: false) }
        if mkdir(path, mode) != 0 {
            if errno == EEXIST {
                try ensureDirectory(path, mode: mode, enforceExistingMode: enforceExistingMode)
                return
            }
            throw HelperUpdateError.failed("Could not create directory \(path): \(String(cString: strerror(errno)))")
        }
        if geteuid() == 0, Darwin.chown(path, 0, 0) != 0 {
            throw HelperUpdateError.failed("Could not set ownership on \(path): \(String(cString: strerror(errno)))")
        }
        if Darwin.chmod(path, mode) != 0 {
            throw HelperUpdateError.failed("Could not set permissions on \(path): \(String(cString: strerror(errno)))")
        }
        var check = stat()
        guard lstat(path, &check) == 0, (check.st_mode & S_IFMT) == S_IFDIR else {
            throw HelperUpdateError.failed("\(path) is not a directory after creation")
        }
    }

    private func lstatInfo(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    private func requireDirectoryNotSymlink(_ path: String, description: String) throws {
        _ = try requireUpdateDirectoryNotSymlink(path: path,
                                                 description: description,
                                                 environment: ownershipEnvironment)
    }

    private func validateExistingAppDirectory(_ path: String, description: String) throws {
        _ = try requireExistingAppDirectoryNotSymlink(path: path,
                                                      description: description,
                                                      environment: ownershipEnvironment)
    }

    private func requireRegularFileNotSymlink(_ path: String, description: String) throws -> UpdatePathEntryInfo {
        try requireUpdateRegularFileNotSymlink(path: path,
                                               description: description,
                                               environment: ownershipEnvironment)
    }

    private func renameItem(atPath source: String, toPath destination: String, description: String) throws {
        if Darwin.rename(source, destination) != 0 {
            let code = errno
            let detail = String(cString: strerror(code))
            if code == EXDEV {
                throw HelperUpdateError.failed("\(description) failed across volumes: \(detail)")
            }
            throw HelperUpdateError.failed("\(description) failed: \(detail)")
        }
        fsyncDirectoryBestEffort((source as NSString).deletingLastPathComponent)
        fsyncDirectoryBestEffort((destination as NSString).deletingLastPathComponent)
    }

    private func cleanupStaleWorkDirectories(excluding: String?) {
        let fm = FileManager.default
        let base = updateStateDirectoryPath(forStatusPath: statusPath)
        guard let names = try? fm.contentsOfDirectory(atPath: base) else { return }
        let excludedName = excluding.map { ($0 as NSString).lastPathComponent }
        for name in staleWorkDirectoryNames(existingNames: names, excluding: excludedName) {
            let path = base + "/" + name
            guard let info = lstatInfo(path), (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            if info.st_uid != 0 && info.st_uid != geteuid() {
                log("update: skipping stale work directory \(name) owned by uid \(info.st_uid)")
                continue
            }
            do {
                try fm.removeItem(atPath: path)
                log("update: removed stale work directory \(name)")
            } catch {
                log("update: could not remove stale work directory \(name): \(error.localizedDescription)")
            }
        }
    }

    private func pruneInAppBackups() {
        let fm = FileManager.default
        let appParent = (appBundlePath as NSString).deletingLastPathComponent
        let appName = (appBundlePath as NSString).lastPathComponent
        guard let names = try? fm.contentsOfDirectory(atPath: appParent) else { return }
        let candidates = inAppBackupPruneCandidates(existingNames: names, appName: appName)
        for name in candidates {
            let path = appParent + "/" + name
            guard let info = lstatInfo(path), (info.st_mode & S_IFMT) == S_IFDIR else {
                log("update: skipping backup cleanup for non-directory \(name)")
                continue
            }
            if shouldSkipInAppBackupPrune(ownerUID: UInt32(info.st_uid),
                                          effectiveUID: UInt32(geteuid())) {
                log("update: skipping backup \(name) owned by uid \(info.st_uid)")
                continue
            }
            do {
                try fm.removeItem(atPath: path)
                log("update: pruned old app backup \(name)")
            } catch {
                log("update: could not prune app backup \(name): \(error.localizedDescription)")
            }
        }
    }

    private func clearJournalAndWorkDir(_ journal: UpdateTransactionJournal) {
        let fm = FileManager.default
        do {
            try fm.removeItem(atPath: journalPath)
        } catch {
            if lstatInfo(journalPath) != nil {
                log("update: could not remove recovery journal: \(error.localizedDescription)")
            }
        }
        let base = URL(fileURLWithPath: updateStateDirectoryPath(forStatusPath: statusPath)).standardizedFileURL.path
        let workURL = URL(fileURLWithPath: journal.workDir).standardizedFileURL
        if workURL.deletingLastPathComponent().path == base,
           workURL.lastPathComponent.hasPrefix("work-") {
            do {
                try fm.removeItem(atPath: workURL.path)
            } catch {
                if lstatInfo(workURL.path) != nil {
                    log("update: could not remove update work directory \(workURL.path): \(error.localizedDescription)")
                }
            }
        } else {
            log("update: refusing to remove unexpected work directory path \(journal.workDir)")
        }
    }

    // MARK: - Update pipeline

    private func runUpdate() {
        var workDir: String?
        var shouldRestart = false
        var reloadPlist = false
        do {
            cleanupStaleWorkDirectories(excluding: nil)
            if readJournal() != nil {
                throw HelperUpdateError.failed(
                    "A previous update left recovery files at \(journalPath); restore the backups or remove the journal before retrying"
                )
            }
            guard let currentVersion = readBundleVersion(at: appBundlePath) else {
                throw HelperUpdateError.failed("Could not read the installed Tailbar version from \(appBundlePath)")
            }
            workDir = try makeWorkDirectory()

            let release = try fetchLatestRelease(workDir: workDir!)
            guard let target = release.version else {
                throw TailbarUpdateSupportError.invalidReleaseTag(release.tagName)
            }
            guard isNewerAppVersion(target, than: currentVersion) else {
                throw HelperUpdateError.failed("Tailbar v\(currentVersion) is already up to date")
            }
            let zipName = expectedReleaseZipName(for: target)
            guard release.containsAsset(named: zipName) else {
                throw TailbarUpdateSupportError.missingReleaseAsset(zipName)
            }

            _ = mutateStatus {
                $0.phase = .downloading
                $0.targetVersion = target
                $0.message = "Downloading Tailbar v\(target)…"
                $0.error = nil
            }
            log("update: downloading v\(target) over installed v\(currentVersion)")
            let baseURL = "\(TailbarUpdateConstants.releaseDownloadBaseURL)/v\(target)"
            let zipPath = workDir! + "/" + zipName
            let shaPath = workDir! + "/" + expectedReleaseSHA256Name(for: target)
            try download(urlString: "\(baseURL)/\(zipName)",
                         outputPath: zipPath,
                         maxTime: 300,
                         maxFilesize: TailbarUpdateConstants.maxArchiveBytes)
            try download(urlString: "\(baseURL)/\(expectedReleaseSHA256Name(for: target))",
                         outputPath: shaPath,
                         maxTime: 30,
                         maxFilesize: TailbarUpdateConstants.maxMetadataBytes)

            _ = mutateStatus {
                $0.phase = .verifying
                $0.message = "Verifying SHA-256 checksum, property lists and code signature…"
            }
            try verifyChecksum(zipPath: zipPath, shaPath: shaPath, expectedZipName: zipName)
            let prepared = try extractAndValidateApp(zipPath: zipPath, workDir: workDir!,
                                                     expectedVersion: target)

            _ = mutateStatus {
                $0.phase = .installing
                $0.message = "Installing Tailbar v\(target)…"
            }
            let journal = try installUpdate(extractedApp: prepared.appPath,
                                            plan: prepared.plan,
                                            workDir: workDir!,
                                            targetVersion: target)
            workDir = nil // journal owns the work directory until restart verification
            reloadPlist = journal.plistChanged

            var restartJournal = journal
            restartJournal.phase = .restartingHelper
            try writeJournal(restartJournal)

            _ = mutateStatus {
                $0.phase = .restartingHelper
                $0.targetVersion = target
                $0.message = "Installed Tailbar v\(target); restarting helper…"
                $0.error = nil
            }
            stateQueue.sync { updating = false }
            log("update: installed v\(target); restarting helper")
            shouldRestart = true
        } catch {
            let message = conciseMessage(error)
            log("update: failed: \(message)")
            if let dir = workDir {
                if readJournal() != nil {
                    log("update: keeping recovery files in \(dir)")
                } else {
                    try? FileManager.default.removeItem(atPath: dir)
                }
                workDir = nil
            }
            _ = mutateStatus {
                $0.phase = .failed
                $0.message = "Update failed"
                $0.error = message
            }
            stateQueue.sync { updating = false }
        }
        if let dir = workDir { try? FileManager.default.removeItem(atPath: dir) }
        if shouldRestart {
            let restart = onRestartRequested
            DispatchQueue.main.async { restart(reloadPlist) }
        }
    }

    private func makeWorkDirectory() throws -> String {
        let base = updateStateDirectoryPath(forStatusPath: statusPath)
        try ensureDirectory(base, mode: 0o700, enforceExistingMode: true)
        let dir = base + "/work-" + UUID().uuidString
        try ensureDirectory(dir, mode: 0o700, enforceExistingMode: false)
        guard let info = lstatInfo(dir),
              (info.st_mode & S_IFMT) == S_IFDIR,
              (info.st_mode & 0o777) == 0o700 else {
            throw HelperUpdateError.failed("Could not create a private update work directory")
        }
        if geteuid() == 0, info.st_uid != 0 {
            throw HelperUpdateError.failed("Update work directory is not owned by root")
        }
        return dir
    }

    private func fetchLatestRelease(workDir: String) throws -> TailbarGitHubRelease {
        let path = workDir + "/latest-release.json"
        try runProcess("/usr/bin/curl", [
            "-fsSL", "--proto", "=https", "--proto-redir", "=https",
            "--max-redirs", "5", "--max-filesize", "\(TailbarUpdateConstants.maxMetadataBytes)",
            "--tlsv1.2", "--retry", "2", "--retry-delay", "2",
            "--connect-timeout", "15", "--max-time", "30",
            "-H", "Accept: application/vnd.github+json",
            "-H", "User-Agent: TailbarHelper",
            "-o", path, TailbarUpdateConstants.latestReleaseAPI.absoluteString
        ], timeout: 45, description: "GitHub release check")
        try verifyDownloadedSize(path: path, limit: TailbarUpdateConstants.maxMetadataBytes)
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try parseTailbarLatestRelease(data)
    }

    private func download(urlString: String, outputPath: String, maxTime: Int, maxFilesize: Int64) throws {
        try runProcess("/usr/bin/curl", [
            "-fsSL", "--proto", "=https", "--proto-redir", "=https",
            "--max-redirs", "5", "--max-filesize", "\(maxFilesize)",
            "--tlsv1.2", "--retry", "3", "--retry-delay", "2",
            "--connect-timeout", "15", "--max-time", "\(maxTime)",
            "-H", "User-Agent: TailbarHelper",
            "-o", outputPath, urlString
        ], timeout: TimeInterval(maxTime + 15), description: "Release download")
        try verifyDownloadedSize(path: outputPath, limit: maxFilesize)
    }

    private func verifyDownloadedSize(path: String, limit: Int64) throws {
        guard let info = lstatInfo(path), (info.st_mode & S_IFMT) == S_IFREG else {
            throw HelperUpdateError.failed("Downloaded file is missing: \(path)")
        }
        guard Int64(info.st_size) <= limit else {
            throw HelperUpdateError.failed("Downloaded file exceeds the \(limit)-byte limit")
        }
    }

    private func verifyChecksum(zipPath: String, shaPath: String, expectedZipName: String) throws {
        let shaText = try String(contentsOfFile: shaPath, encoding: .utf8)
        let expected = try parseChecksumFile(shaText, expectedFileName: expectedZipName)
        let output = try runProcess("/usr/bin/shasum", ["-a", "256", zipPath],
                                    timeout: 30, description: "SHA-256 verification")
        guard let actual = output.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased(),
              actual == expected else {
            throw HelperUpdateError.failed("Downloaded archive SHA-256 does not match the release checksum")
        }
    }

    private func extractAndValidateApp(zipPath: String,
                                       workDir: String,
                                       expectedVersion: String) throws -> (appPath: String, plan: [HelperInstallPlanItem]) {
        let extracted = workDir + "/extracted"
        try ensureDirectory(extracted, mode: 0o700, enforceExistingMode: false)
        try runProcess("/usr/bin/ditto", ["-x", "-k", zipPath, extracted],
                       timeout: 120, description: "Archive extraction")
        // macOS ditto restores archive ownership (for example the non-root CI
        // runner uid stored in the release ZIP), so normalize the extracted
        // tree to root:wheel before any root-owned validation/install step.
        // Symlinks and special files are rejected during preflight without
        // following them and before anything is changed.
        _ = try normalizeExtractedUpdateTree(rootPath: extracted,
                                             description: "Downloaded update archive",
                                             environment: ownershipEnvironment)
        let app = extracted + "/Tailbar.app"
        try requireDirectoryNotSymlink(app, description: "Downloaded Tailbar.app")

        let entries = try scanHelperBundleEntries(appBundlePath: app)
        let plan = try planHelperInstall(entries: entries,
                                         helperDirectoryPath: helperDirectoryPath,
                                         helperPlistPath: helperPlistPath)

        let infoPlistPath = app + "/Contents/Info.plist"
        let plistTemplatePath = app + "/Contents/Resources/Helper/app.tailbar.helperd.plist"
        for (path, description) in [
            (infoPlistPath, "Tailbar.app Info.plist"),
            (plistTemplatePath, "helper LaunchDaemon plist template"),
        ] {
            _ = try requireRegularFileNotSymlink(path, description: description)
            try runProcess("/usr/bin/plutil", ["-lint", path], timeout: 30,
                           description: "Property list validation (\(description))")
        }

        let appExecutable = app + "/Contents/MacOS/Tailbar"
        let executableInfo = try requireRegularFileNotSymlink(appExecutable, description: "Tailbar executable")
        guard (executableInfo.mode & 0o111) != 0 else {
            throw HelperUpdateError.failed("Downloaded Tailbar.app is missing executable Contents/MacOS/Tailbar")
        }
        guard let plist = readInfoPlist(at: app),
              let version = plist["CFBundleShortVersionString"] as? String,
              version == expectedVersion,
              plist["CFBundleIdentifier"] as? String == TailbarUpdateConstants.appBundleIdentifier else {
            throw HelperUpdateError.failed("Downloaded Tailbar.app does not match version v\(expectedVersion)")
        }

        try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", app],
                       timeout: 60, description: "Code signature verification")
        try verifyCodeSignatureIdentities(appPath: app)
        _ = try? runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app],
                            timeout: 30, description: "Quarantine cleanup")
        return (app, plan)
    }

    private func verifyCodeSignatureIdentities(appPath: String) throws {
        let paths = [
            ("Tailbar.app", appPath),
            ("TailbarHelper", appPath + "/Contents/Library/HelperTools/TailbarHelper"),
            ("xray", appPath + "/Contents/Library/HelperTools/xray"),
        ]
        var infos: [CodeSignatureInfo] = []
        for (label, path) in paths {
            let output = try runProcess("/usr/bin/codesign", ["-dv", "--verbose=4", path],
                                        timeout: 30, description: "Code signature identity check (\(label))")
            infos.append(parseCodesignDetails(output))
        }
        try validateCodeSignatureIdentities(app: infos[0], helper: infos[1], xray: infos[2])
    }

    private func scanHelperBundleEntries(appBundlePath: String) throws -> [HelperBundleEntry] {
        var entries: [HelperBundleEntry] = []
        func scan(area: HelperBundleArea, rootPath: String, relativePrefix: String) throws {
            var info = stat()
            if lstat(rootPath, &info) != 0 {
                if errno == ENOENT { return }
                throw HelperUpdateError.failed("Could not inspect \(rootPath): \(String(cString: strerror(errno)))")
            }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                entries.append(HelperBundleEntry(area: area,
                                                 relativePath: relativePrefix.isEmpty ? "." : relativePrefix,
                                                 kind: .symlink,
                                                 isExecutable: false))
                return
            }
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw HelperUpdateError.failed("\(rootPath) is not a directory")
            }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: rootPath)
            } catch {
                throw HelperUpdateError.failed("Could not list \(rootPath): \(error.localizedDescription)")
            }
            for name in names.sorted() {
                let fullPath = rootPath + "/" + name
                let relative = relativePrefix.isEmpty ? name : relativePrefix + "/" + name
                var child = stat()
                guard lstat(fullPath, &child) == 0 else {
                    throw HelperUpdateError.failed("Could not inspect \(fullPath): \(String(cString: strerror(errno)))")
                }
                let kind: HelperBundleEntryKind
                switch (child.st_mode & S_IFMT) {
                case S_IFREG: kind = .regularFile
                case S_IFDIR: kind = .directory
                case S_IFLNK: kind = .symlink
                default: kind = .other
                }
                entries.append(HelperBundleEntry(area: area,
                                                 relativePath: relative,
                                                 kind: kind,
                                                 isExecutable: (child.st_mode & 0o111) != 0))
                if kind == .directory {
                    try scan(area: area, rootPath: fullPath, relativePrefix: relative)
                }
            }
        }
        try scan(area: .helperTools,
                 rootPath: appBundlePath + "/Contents/Library/HelperTools",
                 relativePrefix: "")
        try scan(area: .helperResources,
                 rootPath: appBundlePath + "/Contents/Resources/Helper",
                 relativePrefix: "")
        return entries
    }

    func installUpdate(extractedApp: String,
                       plan: [HelperInstallPlanItem],
                       workDir: String,
                       targetVersion: String) throws -> UpdateTransactionJournal {
        let fm = FileManager.default

        let planSourceForPlist = plan.first { $0.destinationPath == helperPlistPath }
        guard let plistItem = planSourceForPlist else {
            throw HelperUpdateError.failed("Install plan is missing the LaunchDaemon plist")
        }
        let newPlistData = try Data(contentsOf: URL(fileURLWithPath: extractedApp + "/" + plistItem.sourceRelativePath))
        let oldPlistData = try? Data(contentsOf: URL(fileURLWithPath: helperPlistPath))
        let plistChanged = oldPlistData != newPlistData

        // Preflight destination checks and create helper backups in the private work dir
        // before the journal is written and before any installed file is touched.
        let backupDir = workDir + "/helper-backup"
        try ensureDirectory(backupDir, mode: 0o700, enforceExistingMode: false)
        var records: [UpdateTransactionRecord] = []
        for (index, item) in plan.enumerated() {
            let destination = item.destinationPath
            if let info = lstatInfo(destination) {
                guard (info.st_mode & S_IFMT) == S_IFREG else {
                    throw HelperUpdateError.failed("Refusing to replace non-regular file at \(destination)")
                }
                let backupPath = backupDir + "/\(index)-" + (destination as NSString).lastPathComponent
                try fm.copyItem(atPath: destination, toPath: backupPath)
                if geteuid() == 0, Darwin.chown(backupPath, 0, 0) != 0 {
                    throw HelperUpdateError.failed(
                        "Could not set ownership on helper file backup \(backupPath): \(String(cString: strerror(errno)))"
                    )
                }
                _ = try requireRegularFileNotSymlink(backupPath, description: "Helper file backup")
                try fsyncFileStrict(backupPath)
                records.append(UpdateTransactionRecord(destinationPath: destination,
                                                       backupPath: backupPath,
                                                       existedBefore: true))
            } else {
                records.append(UpdateTransactionRecord(destinationPath: destination,
                                                       backupPath: nil,
                                                       existedBefore: false))
            }
        }

        let appExisted = lstatInfo(appBundlePath) != nil
        if appExisted {
            try validateExistingAppDirectory(appBundlePath, description: "Existing Tailbar.app")
        }
        var backupAppPath: String?
        if appExisted {
            let stamp = Self.installTimestamp()
            var candidate = ""
            var allocated = false
            for _ in 0..<5 {
                candidate = makeInAppBackupAppPath(appBundlePath: appBundlePath,
                                                   timestamp: stamp,
                                                   token: Self.randomBackupToken())
                if lstatInfo(candidate) == nil {
                    allocated = true
                    break
                }
            }
            guard allocated else {
                throw HelperUpdateError.failed("Could not allocate a unique backup path for Tailbar.app")
            }
            backupAppPath = candidate
        }

        let journal = UpdateTransactionJournal(
            schemaVersion: 1,
            targetVersion: targetVersion,
            workDir: workDir,
            backupAppPath: backupAppPath,
            appExistedBefore: appExisted,
            helperBackups: records,
            plistPath: helperPlistPath,
            plistChanged: plistChanged,
            phase: .installing,
            startedAt: Date().timeIntervalSince1970
        )
        try writeJournal(journal)

        do {
            try ensureDirectory(helperDirectoryPath, mode: 0o755, enforceExistingMode: true)
            for item in plan {
                let destination = item.destinationPath
                let source = extractedApp + "/" + item.sourceRelativePath
                _ = try requireRegularFileNotSymlink(source, description: "Staged update file")
                let parent = (destination as NSString).deletingLastPathComponent
                if destination == helperPlistPath {
                    try ensureDirectory(parent, mode: 0o755, enforceExistingMode: false)
                } else {
                    try ensureDirectory(parent, mode: 0o755, enforceExistingMode: true)
                }
                try atomicCopyFile(sourcePath: source,
                                   destinationPath: destination,
                                   mode: item.isExecutable ? 0o755 : 0o644)
            }

            // Stage the new app inside the root-only 0700 work directory, never
            // under a predictable name directly in /Applications.
            let stagedApp = workDir + "/staged-Tailbar.app"
            try runProcess("/usr/bin/ditto", [extractedApp, stagedApp], timeout: 120,
                           description: "Staging Tailbar.app")
            // ditto may preserve source ownership on the staged copy; normalize
            // it as well so the root-owned checks and final rename are safe.
            _ = try normalizeExtractedUpdateTree(rootPath: stagedApp,
                                                 description: "Staged Tailbar.app",
                                                 environment: ownershipEnvironment)
            try requireDirectoryNotSymlink(stagedApp, description: "Staged Tailbar.app")
            try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp], timeout: 60,
                           description: "Staged app signature verification")

            let appParent = (appBundlePath as NSString).deletingLastPathComponent
            try ensureDirectory(appParent, mode: 0o755, enforceExistingMode: false)
            if appExisted {
                try validateExistingAppDirectory(appBundlePath, description: "Existing Tailbar.app")
            } else if lstatInfo(appBundlePath) != nil {
                throw HelperUpdateError.failed("Tailbar.app appeared during the update")
            }
            if let backupAppPath, lstatInfo(backupAppPath) != nil {
                throw HelperUpdateError.failed("Backup path \(backupAppPath) already exists")
            }
            if appExisted, let backupAppPath {
                try renameItem(atPath: appBundlePath, toPath: backupAppPath,
                               description: "Back up existing Tailbar.app")
            }
            do {
                try renameItem(atPath: stagedApp, toPath: appBundlePath,
                               description: "Install staged Tailbar.app")
            } catch {
                if appExisted, let backupAppPath, lstatInfo(backupAppPath) != nil {
                    do {
                        try renameItem(atPath: backupAppPath, toPath: appBundlePath,
                                       description: "Restore previous Tailbar.app")
                    } catch let restoreError {
                        throw HelperUpdateError.failed(
                            "\(conciseMessage(error)); also failed to restore previous Tailbar.app: \(conciseMessage(restoreError))"
                        )
                    }
                }
                throw error
            }
            log("update: installed v\(targetVersion) to \(appBundlePath); previous app saved to \(backupAppPath ?? "(none)")")
            return journal
        } catch {
            let primary = conciseMessage(error)
            log("update: install failed: \(primary); rolling back changes")
            let rollbackErrors = rollbackFromJournal(journal)
            if rollbackErrors.isEmpty {
                log("update: rollback complete")
                clearJournalAndWorkDir(journal)
                throw HelperUpdateError.failed("\(primary) (changes rolled back)")
            }
            let details = rollbackErrors.joined(separator: "; ")
            log("update: rollback incomplete: \(details)")
            let appBackupDetail = journal.backupAppPath.map { " and \($0)" } ?? ""
            throw HelperUpdateError.failed(
                "\(primary). Rollback incomplete: \(details). Backups kept in \(workDir)\(appBackupDetail)"
            )
        }
    }

    private func rollbackFromJournal(_ journal: UpdateTransactionJournal) -> [String] {
        let fm = FileManager.default
        var errors: [String] = []
        for record in journal.helperBackups.reversed() {
            do {
                if record.existedBefore {
                    guard let backupPath = record.backupPath else {
                        throw HelperUpdateError.failed("journal has no backup path")
                    }
                    _ = try requireRegularFileNotSymlink(backupPath, description: "Helper file backup")
                    try atomicCopyFile(sourcePath: backupPath,
                                       destinationPath: record.destinationPath,
                                       mode: nil)
                } else if let info = lstatInfo(record.destinationPath) {
                    guard (info.st_mode & S_IFMT) != S_IFDIR else {
                        throw HelperUpdateError.failed("unexpected directory at destination")
                    }
                    try fm.removeItem(atPath: record.destinationPath)
                }
            } catch {
                let message = conciseMessage(error)
                errors.append("helper file \(record.destinationPath): \(message)")
                log("update: rollback error for \(record.destinationPath): \(message)")
            }
        }
        do {
            try rollbackApp(journal)
        } catch {
            let message = conciseMessage(error)
            errors.append("Tailbar.app: \(message)")
            log("update: rollback error for Tailbar.app: \(message)")
        }
        return errors
    }

    private func rollbackApp(_ journal: UpdateTransactionJournal) throws {
        let fm = FileManager.default
        if journal.appExistedBefore {
            guard let backupAppPath = journal.backupAppPath else {
                throw HelperUpdateError.failed("journal has no backup app path")
            }
            if let backupInfo = lstatInfo(backupAppPath) {
                guard (backupInfo.st_mode & S_IFMT) == S_IFDIR else {
                    throw HelperUpdateError.failed("backup \(backupAppPath) is not a real directory")
                }
                if lstatInfo(appBundlePath) != nil {
                    try fm.removeItem(atPath: appBundlePath)
                }
                try renameItem(atPath: backupAppPath, toPath: appBundlePath,
                               description: "Restore previous Tailbar.app")
            } else if lstatInfo(appBundlePath) == nil {
                throw HelperUpdateError.failed(
                    "backup \(backupAppPath) is missing and \(appBundlePath) is absent"
                )
            }
        } else if lstatInfo(appBundlePath) != nil {
            try fm.removeItem(atPath: appBundlePath)
        }
    }

    private func atomicCopyFile(sourcePath: String, destinationPath: String, mode: mode_t?) throws {
        let fm = FileManager.default
        let directory = (destinationPath as NSString).deletingLastPathComponent
        let tempPath = directory + "/." + (destinationPath as NSString).lastPathComponent
            + ".tailbar-update-" + UUID().uuidString
        try fm.copyItem(atPath: sourcePath, toPath: tempPath)
        do {
            if let mode, Darwin.chmod(tempPath, mode) != 0 {
                throw HelperUpdateError.failed("Could not set permissions on \(destinationPath): \(String(cString: strerror(errno)))")
            }
            if geteuid() == 0, Darwin.chown(tempPath, 0, 0) != 0 {
                throw HelperUpdateError.failed("Could not set ownership on \(destinationPath): \(String(cString: strerror(errno)))")
            }
            try fsyncFileStrict(tempPath)
            if Darwin.rename(tempPath, destinationPath) != 0 {
                throw HelperUpdateError.failed("Could not replace \(destinationPath): \(String(cString: strerror(errno)))")
            }
            fsyncDirectoryBestEffort(directory)
        } catch {
            try? fm.removeItem(atPath: tempPath)
            throw error
        }
    }

    private func readInfoPlist(at appPath: String) -> [String: Any]? {
        let infoPath = appPath + "/Contents/Info.plist"
        guard let data = FileManager.default.contents(atPath: infoPath),
              let propertyList = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = propertyList as? [String: Any] else { return nil }
        return dictionary
    }

    private func readBundleVersion(at appPath: String) -> String? {
        guard let version = readInfoPlist(at: appPath)?["CFBundleShortVersionString"] as? String else { return nil }
        return normalizedAppVersion(version)
    }

    @discardableResult
    private func runProcess(_ executable: String, _ arguments: [String],
                            timeout: TimeInterval, description: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOME"] = "/var/root"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let startedAt = Date()
        do {
            try process.run()
        } catch {
            throw HelperUpdateError.failed("Could not start \(description): \(error.localizedDescription)")
        }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
            if process.isRunning { process.terminate() }
        }
        timer.resume()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()

        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            if process.terminationReason == .uncaughtSignal,
               Date().timeIntervalSince(startedAt) >= timeout - 0.5 {
                throw HelperUpdateError.failed("\(description) timed out after \(Int(timeout))s")
            }
            let detail = conciseCommandOutput(output)
            throw HelperUpdateError.failed(detail.isEmpty
                ? "\(description) failed (exit \(process.terminationStatus))"
                : "\(description) failed: \(detail)")
        }
        return output
    }

    private func conciseCommandOutput(_ raw: String) -> String {
        let lines = raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = lines.last else { return "" }
        return last.count > 240 ? String(last.prefix(240)) + "…" : last
    }

    private func conciseMessage(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Unknown update error" }
        return text.count > 600 ? String(text.prefix(600)) + "…" : text
    }

    private static func installTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func randomBackupToken() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
    }
}

/// Reloads the LaunchDaemon plist only when its content changed. A small
/// ephemeral one-shot launchd job waits for the old helper to exit, boots the
/// job out, bootstraps the real plist and removes its own plist/job so no extra
/// background items remain. Only active when running as root with the standard
/// installed plist path; tests and temporary paths never touch launchd.
enum HelperLaunchdPlistReload {
    static func schedule(plistPath: String, waitForCurrentProcessExit: Bool) {
        guard geteuid() == 0,
              URL(fileURLWithPath: plistPath).standardizedFileURL.path
                == URL(fileURLWithPath: TailbarUpdateConstants.helperPlistPath).standardizedFileURL.path else {
            return
        }
        let label = TailbarUpdateConstants.helperDaemonLabel
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        let selfLabel = "app.tailbar.helperd.reload.\(token)"
        let selfPlist = "/Library/LaunchDaemons/\(selfLabel).plist"
        let oldPID = waitForCurrentProcessExit ? getpid() : 0
        let logPath = XrayHelperConstants.logPath
        let script = """
        old_pid="$1"; plist="$2"; label="$3"; self_label="$4"; self_plist="$5"; log="$6"
        if [ "$old_pid" -gt 0 ]; then
          i=0
          while /bin/kill -0 "$old_pid" 2>/dev/null && [ "$i" -lt 300 ]; do /bin/sleep 0.2; i=$((i+1)); done
        else
          /bin/sleep 1
        fi
        /bin/launchctl bootout "system/$label" >/dev/null 2>&1 || true
        i=0
        while [ "$i" -lt 100 ] && /bin/launchctl print "system/$label" >/dev/null 2>&1; do /bin/sleep 0.2; i=$((i+1)); done
        /bin/launchctl enable "system/$label" >/dev/null 2>&1 || true
        if ! /bin/launchctl bootstrap system "$plist" >>"$log" 2>&1; then
          /bin/echo "$(/bin/date '+%Y-%m-%d %H:%M:%S') [tailbar-helper] launchd plist reload bootstrap failed" >>"$log" 2>/dev/null || true
        fi
        /bin/rm -f "$self_plist"
        /bin/launchctl bootout "system/$self_label" >/dev/null 2>&1 || true
        """
        let job: [String: Any] = [
            "Label": selfLabel,
            "ProgramArguments": [
                "/bin/sh", "-c", script, "tailbar-helperd-reload",
                String(oldPID), plistPath, label, selfLabel, selfPlist, logPath,
            ],
            "RunAtLoad": true,
            "ProcessType": "Background",
            "StandardOutPath": "/dev/null",
            "StandardErrorPath": "/dev/null",
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: selfPlist), options: .atomic)
            _ = Darwin.chown(selfPlist, 0, 0)
            _ = Darwin.chmod(selfPlist, 0o644)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["bootstrap", "system", selfPlist]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                try? FileManager.default.removeItem(atPath: selfPlist)
                appendStandardLog("launchd plist reload job bootstrap failed (exit \(process.terminationStatus))")
            }
        } catch {
            try? FileManager.default.removeItem(atPath: selfPlist)
            appendStandardLog("launchd plist reload setup failed: \(error.localizedDescription)")
        }
    }

    private static func appendStandardLog(_ message: String) {
        let path = XrayHelperConstants.logPath
        let line = "[tailbar-helper] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        _ = data.withUnsafeBytes { rawBuffer in
            Darwin.write(fd, rawBuffer.baseAddress, data.count)
        }
        close(fd)
    }
}
