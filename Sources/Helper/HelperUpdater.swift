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
/// SHA-256 checksum and code signature, then install Tailbar.app and the
/// helper's own runtime files. The helper exits afterwards so launchd restarts
/// it with the new binary/resources; the app relaunches itself.
final class HelperUpdater {
    typealias Log = (String) -> Void

    private struct InstallFile {
        let sourcePath: String
        let destinationPath: String
        let mode: mode_t
    }

    private struct BackupEntry {
        let destinationPath: String
        let backupPath: String?
    }

    private let appBundlePath: String
    private let helperDirectoryPath: String
    private let helperPlistPath: String
    private let statusPath: String
    private let log: Log
    private let onRestartRequested: () -> Void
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
        onRestartRequested: @escaping () -> Void
    ) {
        self.appBundlePath = appBundlePath
        self.helperDirectoryPath = helperDirectoryPath
        self.helperPlistPath = helperPlistPath
        self.statusPath = statusPath
        self.log = log
        self.onRestartRequested = onRestartRequested
        self.status = AppUpdateStatus(phase: .idle, updatedAt: Date().timeIntervalSince1970)

        if let data = FileManager.default.contents(atPath: statusPath),
           let loaded = try? JSONDecoder().decode(AppUpdateStatus.self, from: data) {
            if loaded.phase.isActive {
                var recovered = loaded
                recovered.phase = .failed
                recovered.message = "Update was interrupted before completion"
                recovered.error = "The previous update did not finish; check for updates and try again."
                recovered.updatedAt = Date().timeIntervalSince1970
                self.status = recovered
                persistLocked(recovered)
                log("update: marked interrupted previous update as failed")
            } else {
                self.status = loaded
            }
        }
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
        let fm = FileManager.default
        let directory = (statusPath as NSString).deletingLastPathComponent
        do {
            try fm.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(value)
            try data.write(to: URL(fileURLWithPath: statusPath), options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: statusPath)
        } catch {
            log("update: could not persist status: \(error.localizedDescription)")
        }
    }

    // MARK: - Update pipeline

    private func runUpdate() {
        var workDir: String?
        var shouldRestart = false
        do {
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
            try download(urlString: "\(baseURL)/\(zipName)", outputPath: zipPath, maxTime: 300)
            try download(urlString: "\(baseURL)/\(expectedReleaseSHA256Name(for: target))",
                         outputPath: shaPath, maxTime: 30)

            _ = mutateStatus {
                $0.phase = .verifying
                $0.message = "Verifying SHA-256 checksum and code signature…"
            }
            try verifyChecksum(zipPath: zipPath, shaPath: shaPath, expectedZipName: zipName)
            let extractedApp = try extractAndValidateApp(zipPath: zipPath, workDir: workDir!,
                                                          expectedVersion: target)

            _ = mutateStatus {
                $0.phase = .installing
                $0.message = "Installing Tailbar v\(target)…"
            }
            try installUpdate(extractedApp: extractedApp, workDir: workDir!, targetVersion: target)

            _ = mutateStatus {
                $0.phase = .installed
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
            if let dir = workDir { try? FileManager.default.removeItem(atPath: dir) }
            workDir = nil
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
            DispatchQueue.main.async { restart() }
        }
    }

    private func makeWorkDirectory() throws -> String {
        let fm = FileManager.default
        let base = (statusPath as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: base, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let dir = base + "/work-" + UUID().uuidString
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func fetchLatestRelease(workDir: String) throws -> TailbarGitHubRelease {
        let path = workDir + "/latest-release.json"
        try runProcess("/usr/bin/curl", [
            "-fsSL", "--proto", "=https", "--tlsv1.2",
            "--retry", "2", "--retry-delay", "2",
            "--connect-timeout", "15", "--max-time", "30",
            "-H", "Accept: application/vnd.github+json",
            "-H", "User-Agent: TailbarHelper",
            "-o", path, TailbarUpdateConstants.latestReleaseAPI.absoluteString
        ], timeout: 45, description: "GitHub release check")
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try parseTailbarLatestRelease(data)
    }

    private func download(urlString: String, outputPath: String, maxTime: Int) throws {
        try runProcess("/usr/bin/curl", [
            "-fsSL", "--proto", "=https", "--tlsv1.2",
            "--retry", "3", "--retry-delay", "2",
            "--connect-timeout", "15", "--max-time", "\(maxTime)",
            "-H", "User-Agent: TailbarHelper",
            "-o", outputPath, urlString
        ], timeout: TimeInterval(maxTime + 15), description: "Release download")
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

    private func extractAndValidateApp(zipPath: String, workDir: String, expectedVersion: String) throws -> String {
        let extracted = workDir + "/extracted"
        try FileManager.default.createDirectory(atPath: extracted, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try runProcess("/usr/bin/ditto", ["-x", "-k", zipPath, extracted],
                       timeout: 120, description: "Archive extraction")
        let app = extracted + "/Tailbar.app"
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: app, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw HelperUpdateError.failed("Downloaded archive does not contain Tailbar.app")
        }
        let requiredExecutables = [
            "/Contents/MacOS/Tailbar",
            "/Contents/Library/HelperTools/TailbarHelper",
            "/Contents/Library/HelperTools/xray",
            "/Contents/Resources/Helper/tailscaled-wrapper.sh",
            "/Contents/Resources/Helper/tailscale-watchdog.sh"
        ]
        for relative in requiredExecutables {
            guard fm.isExecutableFile(atPath: app + relative) else {
                throw HelperUpdateError.failed("Downloaded Tailbar.app is missing executable \(relative)")
            }
        }
        let requiredFiles = [
            "/Contents/Info.plist",
            "/Contents/Library/HelperTools/geoip.dat",
            "/Contents/Library/HelperTools/geosite.dat",
            "/Contents/Resources/Helper/app.tailbar.helperd.plist"
        ]
        for relative in requiredFiles {
            guard fm.fileExists(atPath: app + relative) else {
                throw HelperUpdateError.failed("Downloaded Tailbar.app is missing \(relative)")
            }
        }
        guard let plist = readInfoPlist(at: app),
              let version = plist["CFBundleShortVersionString"] as? String,
              version == expectedVersion,
              plist["CFBundleIdentifier"] as? String == "app.tailbar.menubar" else {
            throw HelperUpdateError.failed("Downloaded Tailbar.app does not match version v\(expectedVersion)")
        }
        try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", app],
                       timeout: 60, description: "Code signature verification")
        _ = try? runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app],
                            timeout: 30, description: "Quarantine cleanup")
        return app
    }

    private func installUpdate(extractedApp: String, workDir: String, targetVersion: String) throws {
        let fm = FileManager.default
        let helperDir = helperDirectoryPath
        let resourcesDir = helperDir + "/Resources"
        try ensureRootDirectory(helperDir, mode: 0o755)
        try ensureRootDirectory(resourcesDir, mode: 0o755)

        let files = [
            InstallFile(sourcePath: extractedApp + "/Contents/Library/HelperTools/TailbarHelper",
                        destinationPath: helperDir + "/TailbarHelper", mode: 0o755),
            InstallFile(sourcePath: extractedApp + "/Contents/Library/HelperTools/xray",
                        destinationPath: helperDir + "/xray", mode: 0o755),
            InstallFile(sourcePath: extractedApp + "/Contents/Library/HelperTools/geoip.dat",
                        destinationPath: helperDir + "/geoip.dat", mode: 0o644),
            InstallFile(sourcePath: extractedApp + "/Contents/Library/HelperTools/geosite.dat",
                        destinationPath: helperDir + "/geosite.dat", mode: 0o644),
            InstallFile(sourcePath: extractedApp + "/Contents/Resources/Helper/tailscaled-wrapper.sh",
                        destinationPath: resourcesDir + "/tailscaled-wrapper.sh", mode: 0o755),
            InstallFile(sourcePath: extractedApp + "/Contents/Resources/Helper/tailscale-watchdog.sh",
                        destinationPath: resourcesDir + "/tailscale-watchdog.sh", mode: 0o755),
            InstallFile(sourcePath: extractedApp + "/Contents/Resources/Helper/app.tailbar.helperd.plist",
                        destinationPath: helperPlistPath, mode: 0o644)
        ]
        for item in files {
            guard fm.fileExists(atPath: item.sourcePath) else {
                throw HelperUpdateError.failed("Staged update is missing \((item.sourcePath as NSString).lastPathComponent)")
            }
        }

        let backupDir = workDir + "/helper-backup"
        try fm.createDirectory(atPath: backupDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var backups: [BackupEntry] = []
        var stagedApp: String?

        do {
            for (index, item) in files.enumerated() {
                var backupPath: String?
                if fm.fileExists(atPath: item.destinationPath) {
                    let candidate = backupDir + "/\(index)-\((item.destinationPath as NSString).lastPathComponent)"
                    try fm.copyItem(atPath: item.destinationPath, toPath: candidate)
                    backupPath = candidate
                }
                backups.append(BackupEntry(destinationPath: item.destinationPath, backupPath: backupPath))
                try atomicCopyFile(sourcePath: item.sourcePath, destinationPath: item.destinationPath,
                                   mode: item.mode)
            }

            let stamp = Self.installTimestamp()
            let appParent = (appBundlePath as NSString).deletingLastPathComponent
            let appName = (appBundlePath as NSString).lastPathComponent
            let staged = appParent + "/" + appName + ".staged-update-\(stamp)"
            let backupApp = appParent + "/" + appName + ".backup-\(stamp)"
            stagedApp = staged
            guard !fm.fileExists(atPath: staged), !fm.fileExists(atPath: backupApp) else {
                throw HelperUpdateError.failed("Update staging path already exists; try again")
            }
            try runProcess("/usr/bin/ditto", [extractedApp, staged], timeout: 120,
                           description: "Staging Tailbar.app")
            try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged], timeout: 60,
                           description: "Staged app signature verification")
            let hadExistingApp = fm.fileExists(atPath: appBundlePath)
            if hadExistingApp {
                try fm.moveItem(atPath: appBundlePath, toPath: backupApp)
            }
            do {
                try fm.moveItem(atPath: staged, toPath: appBundlePath)
                stagedApp = nil
            } catch {
                if hadExistingApp { try? fm.moveItem(atPath: backupApp, toPath: appBundlePath) }
                throw error
            }
            log("update: installed v\(targetVersion) to \(appBundlePath); previous app saved to \(backupApp)")
        } catch {
            if let staged = stagedApp, fm.fileExists(atPath: staged) {
                try? fm.removeItem(atPath: staged)
            }
            rollbackHelperFiles(backups)
            throw error
        }
    }

    private func rollbackHelperFiles(_ backups: [BackupEntry]) {
        let fm = FileManager.default
        for entry in backups.reversed() {
            if let backupPath = entry.backupPath, fm.fileExists(atPath: backupPath) {
                try? atomicCopyFile(sourcePath: backupPath, destinationPath: entry.destinationPath, mode: nil)
            } else {
                try? fm.removeItem(atPath: entry.destinationPath)
            }
        }
    }

    private func ensureRootDirectory(_ path: String, mode: mode_t) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw HelperUpdateError.failed("\(path) is not a directory")
            }
            _ = Darwin.chown(path, 0, 0)
            _ = Darwin.chmod(path, mode)
        } else {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: NSNumber(value: mode)])
            _ = Darwin.chown(path, 0, 0)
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
            if Darwin.rename(tempPath, destinationPath) != 0 {
                throw HelperUpdateError.failed("Could not replace \(destinationPath): \(String(cString: strerror(errno)))")
            }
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
        return text.count > 400 ? String(text.prefix(400)) + "…" : text
    }

    private static func installTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
