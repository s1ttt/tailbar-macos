import Darwin
import Foundation

/// Root-owned Xray configuration store. Writes config.json atomically inside
/// a 0700 root:wheel directory and refuses symlinked directory components or
/// leaves. Temporary validation files are 0600 and always removed.
final class XrayConfigStore {
    let directoryPath: String
    var configFilePath: String { directoryPath + "/config.json" }
    private var directoryFD: Int32 = -1
    private var temporaryNames: Set<String> = []

    init(directoryPath: String) {
        self.directoryPath = directoryPath
    }

    deinit {
        if directoryFD >= 0 { Darwin.close(directoryFD) }
    }

    func prepare() throws {
        if directoryFD >= 0 { return }
        try createDirectoryWithoutSymlinks()
        let fd = open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw XrayConfigStoreError.posix("open \(directoryPath)", errno)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            Darwin.close(fd)
            throw XrayConfigStoreError.notDirectory(directoryPath)
        }
        if geteuid() == 0 {
            if fchown(fd, 0, 0) != 0 {
                let code = errno
                Darwin.close(fd)
                throw XrayConfigStoreError.posix("chown \(directoryPath)", code)
            }
        }
        if fchmod(fd, 0o700) != 0 {
            let code = errno
            Darwin.close(fd)
            throw XrayConfigStoreError.posix("chmod \(directoryPath)", code)
        }
        directoryFD = fd
        try cleanupStaleTemporaryFiles()
    }

    private func createDirectoryWithoutSymlinks() throws {
        guard directoryPath.hasPrefix("/") else {
            throw XrayConfigStoreError.invalidPath(directoryPath)
        }
        let components = directoryPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { throw XrayConfigStoreError.invalidPath(directoryPath) }
        var current = ""
        for component in components {
            current += "/" + component
            var info = stat()
            if lstat(current, &info) == 0 {
                if (info.st_mode & S_IFMT) == S_IFLNK {
                    throw XrayConfigStoreError.symlinkComponent(current)
                }
                if (info.st_mode & S_IFMT) != S_IFDIR {
                    throw XrayConfigStoreError.notDirectory(current)
                }
                continue
            }
            guard errno == ENOENT else {
                throw XrayConfigStoreError.posix("lstat \(current)", errno)
            }
            if mkdir(current, 0o700) != 0 {
                let code = errno
                if code == EEXIST {
                    var retry = stat()
                    guard lstat(current, &retry) == 0, (retry.st_mode & S_IFMT) == S_IFDIR else {
                        throw XrayConfigStoreError.notDirectory(current)
                    }
                    continue
                }
                throw XrayConfigStoreError.posix("mkdir \(current)", code)
            }
            if geteuid() == 0 {
                if chown(current, 0, 0) != 0 {
                    throw XrayConfigStoreError.posix("chown \(current)", errno)
                }
            }
            if chmod(current, 0o700) != 0 {
                throw XrayConfigStoreError.posix("chmod \(current)", errno)
            }
        }
    }

    private func writeAll(fd: Int32, data: Data) throws {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                throw XrayConfigStoreError.posix("write", errno)
            }
        }
    }

    private func openNewFile(_ name: String) throws -> Int32 {
        let fd = openat(
            directoryFD,
            name,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            0o600
        )
        guard fd >= 0 else {
            throw XrayConfigStoreError.posix("create \(name)", errno)
        }
        if geteuid() == 0 {
            if fchown(fd, 0, 0) != 0 || fchmod(fd, 0o600) != 0 {
                let code = errno
                Darwin.close(fd)
                unlinkat(directoryFD, name, 0)
                throw XrayConfigStoreError.posix("set ownership on \(name)", code)
            }
        } else if fchmod(fd, 0o600) != 0 {
            let code = errno
            Darwin.close(fd)
            unlinkat(directoryFD, name, 0)
            throw XrayConfigStoreError.posix("chmod \(name)", code)
        }
        return fd
    }

    func writeConfig(_ data: Data) throws {
        try prepare()
        let temporaryName = ".tmp-" + UUID().uuidString + ".json"
        let fd = try openNewFile(temporaryName)
        do {
            try writeAll(fd: fd, data: data)
            guard fsync(fd) == 0 else {
                throw XrayConfigStoreError.posix("fsync \(temporaryName)", errno)
            }
            Darwin.close(fd)
        } catch {
            Darwin.close(fd)
            unlinkat(directoryFD, temporaryName, 0)
            throw error
        }
        // renameat replaces the directory entry atomically and never follows a
        // symlink at config.json.
        guard renameat(directoryFD, temporaryName, directoryFD, "config.json") == 0 else {
            let code = errno
            unlinkat(directoryFD, temporaryName, 0)
            throw XrayConfigStoreError.posix("rename config.json", code)
        }
        _ = fsync(directoryFD)
    }

    /// Writes a 0600 validation copy and returns its absolute path. The caller
    /// must remove it with removeTemporaryFile(path:).
    func writeTemporaryConfig(_ data: Data) throws -> String {
        try prepare()
        let name = ".validate-" + UUID().uuidString + ".json"
        let fd = try openNewFile(name)
        do {
            try writeAll(fd: fd, data: data)
            guard fsync(fd) == 0 else {
                throw XrayConfigStoreError.posix("fsync \(name)", errno)
            }
            Darwin.close(fd)
        } catch {
            Darwin.close(fd)
            unlinkat(directoryFD, name, 0)
            throw error
        }
        temporaryNames.insert(name)
        return directoryPath + "/" + name
    }

    func removeTemporaryFile(path: String) {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if directoryFD >= 0 {
            unlinkat(directoryFD, name, 0)
        }
        temporaryNames.remove(name)
    }

    func cleanupTemporaryFiles() {
        if directoryFD >= 0 {
            for name in temporaryNames {
                unlinkat(directoryFD, name, 0)
            }
        }
        temporaryNames.removeAll()
    }

    private func cleanupStaleTemporaryFiles() throws {
        guard directoryFD >= 0, let directory = fdopendir(dup(directoryFD)) else {
            throw XrayConfigStoreError.posix("fdopendir", errno)
        }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { rawBuffer -> String in
                guard let base = rawBuffer.bindMemory(to: CChar.self).baseAddress else { return "" }
                return String(cString: base)
            }
            guard name.hasPrefix(".validate-") || name.hasPrefix(".tmp-") else { continue }
            unlinkat(directoryFD, name, 0)
        }
    }

    func removeConfig() throws {
        try prepare()
        if unlinkat(directoryFD, "config.json", 0) != 0 && errno != ENOENT {
            throw XrayConfigStoreError.posix("remove config.json", errno)
        }
    }

    // MARK: - Auxiliary root-owned files (state.json, routes marker, pf rules)

    private func validatedAuxiliaryName(_ name: String) throws -> String {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), name != "config.json" else {
            throw XrayConfigStoreError.invalidPath(directoryPath + "/" + name)
        }
        return name
    }

    func writeManagedFile(name: String, data: Data) throws {
        let target = try validatedAuxiliaryName(name)
        try prepare()
        let temporaryName = ".tmp-" + UUID().uuidString + ".aux"
        let fd = try openNewFile(temporaryName)
        do {
            try writeAll(fd: fd, data: data)
            guard fsync(fd) == 0 else {
                throw XrayConfigStoreError.posix("fsync \(temporaryName)", errno)
            }
            Darwin.close(fd)
        } catch {
            Darwin.close(fd)
            unlinkat(directoryFD, temporaryName, 0)
            throw error
        }
        guard renameat(directoryFD, temporaryName, directoryFD, target) == 0 else {
            let code = errno
            unlinkat(directoryFD, temporaryName, 0)
            throw XrayConfigStoreError.posix("rename \(target)", code)
        }
        _ = fsync(directoryFD)
    }

    func readManagedFile(name: String) -> Data? {
        guard (try? validatedAuxiliaryName(name)) != nil, (try? prepare()) != nil else { return nil }
        let fd = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let capacity = buffer.count
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base, capacity)
            }
            if count > 0 {
                result.append(contentsOf: buffer[0..<count])
                if result.count > 4 * 1024 * 1024 { return nil }
            } else if count == 0 {
                return result
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    func removeManagedFile(name: String) throws {
        let target = try validatedAuxiliaryName(name)
        try prepare()
        if unlinkat(directoryFD, target, 0) != 0 && errno != ENOENT {
            throw XrayConfigStoreError.posix("remove \(target)", errno)
        }
        _ = fsync(directoryFD)
    }

    func fileExistsManaged(name: String) -> Bool {
        guard (try? validatedAuxiliaryName(name)) != nil, (try? prepare()) != nil else { return false }
        let fd = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW)
        if fd >= 0 { Darwin.close(fd); return true }
        return false
    }

    func close() {
        cleanupTemporaryFiles()
        if directoryFD >= 0 {
            Darwin.close(directoryFD)
            directoryFD = -1
        }
    }
}

enum XrayConfigStoreError: Error, LocalizedError {
    case invalidPath(String)
    case symlinkComponent(String)
    case notDirectory(String)
    case posix(String, Int32)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return "invalid Xray config directory path: \(path)"
        case .symlinkComponent(let path):
            return "refusing symlinked Xray config directory component: \(path)"
        case .notDirectory(let path):
            return "Xray config path is not a directory: \(path)"
        case .posix(let operation, let code):
            return "\(operation) failed: \(String(cString: strerror(code)))"
        }
    }
}

enum XraySupervisorError: Error, LocalizedError {
    case binaryMissing(String)
    case validationFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryMissing(let path):
            return "Xray binary is missing or not executable at \(path)"
        case .validationFailed(let message):
            return message
        }
    }
}

/// Supervises one root-owned xray process. Validation (`xray run -test`) runs
/// before touching a currently running instance. Unexpected exits are retried
/// with 1, 2, 4 ... 60 s exponential backoff until an explicit stop. While a
/// restart is pending the state is `failed` with `lastError` set.
final class XraySupervisor {
    let binaryPath: String
    let log: AppendLog
    let store: XrayConfigStore
    let stopTimeout: TimeInterval
    let validationTimeout: TimeInterval
    let networkGuard: XrayNetworkGuard

    private(set) var state: XrayState = .disabled
    private var process: Process?
    private var activeConfigId: String?
    private var activeTunParameters = XrayTunParameters()
    private var hasActiveConfig = false
    private var startedAt: Date?
    private var lastError: String?
    private var nextRestart: Date?
    private var restartDelay: TimeInterval = 1
    private var restartAttempt = 0
    private var shuttingDown = false

    init(
        binaryPath: String,
        configDirectoryPath: String,
        log: AppendLog,
        stopTimeout: TimeInterval = 5,
        validationTimeout: TimeInterval = 10
    ) {
        self.binaryPath = binaryPath
        self.log = log
        self.store = XrayConfigStore(directoryPath: configDirectoryPath)
        self.stopTimeout = stopTimeout
        self.validationTimeout = validationTimeout
        self.networkGuard = XrayNetworkGuard(store: store, log: log, binaryPath: binaryPath)
        do {
            try store.prepare()
        } catch {
            log.write("warning: could not prepare Xray config directory: \(error.localizedDescription)")
        }
        networkGuard.emergencyCleanup()
    }

    // MARK: - IPC operations

    func handleRequest(_ request: XrayHelperRequest) -> XrayHelperResponse {
        guard request.version == XrayHelperConstants.protocolVersion else {
            return .failure(
                id: request.id,
                code: .unsupportedVersion,
                message: "unsupported protocol version \(request.version); expected \(XrayHelperConstants.protocolVersion)"
            )
        }
        switch request.action {
        case .start:
            return start(config: request.config, configId: request.configId, requestID: request.id)
        case .stop:
            return stopAndReport(requestID: request.id)
        case .status:
            return .success(id: request.id, status: currentStatus())
        case .installUpdate, .updateStatus:
            return .failure(id: request.id, code: .invalidRequest, message: "unsupported action for the Xray supervisor")
        }
    }

    private func start(config: JSONValue?, configId: String?, requestID: String?) -> XrayHelperResponse {
        guard let config else {
            return .failure(id: requestID, code: .invalidRequest, message: "start requires a config JSON object")
        }
        if let configId, !isValidConfigID(configId) {
            return .failure(
                id: requestID,
                code: .invalidRequest,
                message: "configId must be at most \(XrayHelperConstants.maxConfigIDLength) characters without control characters"
            )
        }

        do {
            let sanitized = try XrayConfigSanitizer.sanitized(config)
            let tunParameters = XrayNetworkConfigParser.tunParameters(from: sanitized).normalized()
            let data: Data
            do {
                data = try XrayConfigSanitizer.encode(sanitized)
            } catch {
                throw XraySupervisorError.validationFailed(
                    "Could not encode Xray config: \(error.localizedDescription)"
                )
            }
            try validateWithXray(data)

            // Validation passed: only now replace any running/pending instance.
            // The pf fail-closed anchor stays engaged across the switch when
            // an older Xray session was already active, and is engaged before
            // launching the new process when starting from disabled.
            stopProcessLocked()
            nextRestart = nil
            do {
                try store.writeConfig(data)
            } catch {
                hasActiveConfig = false
                activeConfigId = nil
                state = .failed
                lastError = "Could not write Xray config: \(error.localizedDescription)"
                log.write(lastError ?? "Could not write Xray config")
                _ = networkGuard.update(enabled: false, state: .failed, configId: nil, pid: nil, tun: activeTunParameters)
                return .failure(id: requestID, code: .startFailed, message: lastError ?? "Could not write Xray config")
            }

            activeConfigId = configId
            activeTunParameters = tunParameters
            hasActiveConfig = true
            restartDelay = 1
            restartAttempt = 0
            lastError = nil
            nextRestart = nil
            state = .starting
            _ = networkGuard.update(
                enabled: true,
                state: .starting,
                configId: activeConfigId,
                pid: nil,
                tun: activeTunParameters
            )

            if launchXray() {
                return .success(id: requestID, status: currentStatus())
            }
            return .failure(
                id: requestID,
                code: .startFailed,
                message: lastError ?? "Failed to launch xray"
            )
        } catch {
            let message = error.localizedDescription
            log.write("start rejected: \(message)")
            if !hasActiveConfig {
                state = .failed
                lastError = message
            }
            return .failure(id: requestID, code: .validationFailed, message: message)
        }
    }

    private func stopAndReport(requestID: String?) -> XrayHelperResponse {
        let status = stop()
        return .success(id: requestID, status: status)
    }

    func stop() -> XrayStatus {
        nextRestart = nil
        hasActiveConfig = false
        stopProcessLocked()
        activeConfigId = nil
        lastError = nil
        restartDelay = 1
        restartAttempt = 0
        state = .disabled
        do {
            try store.removeConfig()
        } catch {
            log.write("warning: could not remove active Xray config: \(error.localizedDescription)")
        }
        store.cleanupTemporaryFiles()
        _ = networkGuard.update(
            enabled: false,
            state: .disabled,
            configId: nil,
            pid: nil,
            tun: activeTunParameters
        )
        log.write("xray stopped (disabled)")
        return currentStatus()
    }

    func currentStatus() -> XrayStatus {
        var uptime: Int?
        if state == .running, let startedAt {
            uptime = max(0, Int(Date().timeIntervalSince(startedAt)))
        }
        let guardStatus = networkGuard.statusSnapshot()
        return XrayStatus(
            state: state,
            pid: process.map { Int($0.processIdentifier) },
            lastError: lastError,
            uptimeSeconds: uptime,
            configId: activeConfigId,
            failClosed: guardStatus.failClosed,
            tunInterface: guardStatus.tunInterface,
            routesReady: guardStatus.routesReady
        )
    }

    // MARK: - Lifecycle

    func tick() {
        guard !shuttingDown else { return }

        if let runningProcess = process, !runningProcess.isRunning {
            handleUnexpectedExit(runningProcess)
        }

        if process == nil, hasActiveConfig, let nextRestart, Date() >= nextRestart {
            self.nextRestart = nil
            log.write("restarting xray after failure (attempt \(restartAttempt + 1))")
            state = .starting
            _ = networkGuard.update(
                enabled: true,
                state: .starting,
                configId: activeConfigId,
                pid: nil,
                tun: activeTunParameters
            )
            _ = launchXray()
        }

        networkGuard.tick()
    }

    func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        nextRestart = nil
        hasActiveConfig = false
        stopProcessLocked()
        store.cleanupTemporaryFiles()
        do {
            try store.removeConfig()
        } catch {
            log.write("warning: could not remove Xray config during shutdown: \(error.localizedDescription)")
        }
        networkGuard.shutdown()
        store.close()
        activeConfigId = nil
        state = .disabled
        log.write("xray supervisor shut down")
    }

    // MARK: - Process management

    private func handleUnexpectedExit(_ exited: Process) {
        let pid = exited.processIdentifier
        let status = exited.terminationStatus
        let reason = exited.terminationReason
        let ran = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        process = nil
        startedAt = nil
        if ran >= 30 {
            restartDelay = 1
            restartAttempt = 0
        }
        state = .failed
        lastError = "xray exited unexpectedly (status \(status), reason \(reason.rawValue))"
        log.write("xray (pid \(pid)) exited with status \(status), reason \(reason.rawValue) after \(Int(ran))s")
        _ = networkGuard.update(
            enabled: true,
            state: .failed,
            configId: activeConfigId,
            pid: nil,
            tun: activeTunParameters
        )
        scheduleRestartLocked()
    }

    private func scheduleRestartLocked() {
        let delay = restartDelay
        nextRestart = Date().addingTimeInterval(delay)
        restartAttempt += 1
        log.write("xray will restart in \(Int(delay))s (attempt \(restartAttempt))")
        restartDelay = min(restartDelay * 2, 60)
    }

    @discardableResult
    private func launchXray() -> Bool {
        guard !shuttingDown else { return false }
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            state = .failed
            lastError = "Xray binary is missing or not executable at \(binaryPath)"
            log.write(lastError ?? "Xray binary missing")
            _ = networkGuard.update(enabled: true, state: .failed, configId: activeConfigId, pid: nil, tun: activeTunParameters)
            scheduleRestartLocked()
            return false
        }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: binaryPath)
        child.arguments = ["run", "-c", store.configFilePath]
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = log.childHandle
        child.standardError = log.childHandle
        child.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": "/var/root",
        ]

        state = .starting
        log.write("starting xray (config \(activeConfigId ?? "<none>"))")
        do {
            try child.run()
        } catch {
            state = .failed
            lastError = "Failed to launch xray: \(error.localizedDescription)"
            log.write(lastError ?? "Failed to launch xray")
            _ = networkGuard.update(enabled: true, state: .failed, configId: activeConfigId, pid: nil, tun: activeTunParameters)
            scheduleRestartLocked()
            return false
        }

        process = child
        startedAt = Date()
        nextRestart = nil
        state = .running
        lastError = nil
        log.write("xray started (pid \(child.processIdentifier))")
        _ = networkGuard.update(
            enabled: true,
            state: .running,
            configId: activeConfigId,
            pid: Int(child.processIdentifier),
            tun: activeTunParameters
        )
        return true
    }

    private func stopProcessLocked() {
        guard let child = process else { return }
        if child.isRunning {
            log.write("stopping xray (pid \(child.processIdentifier)) with SIGTERM")
            child.terminate()
            let deadline = Date().addingTimeInterval(stopTimeout)
            while child.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if child.isRunning {
                log.write("xray did not exit after SIGTERM; sending SIGKILL")
                kill(child.processIdentifier, SIGKILL)
                let killDeadline = Date().addingTimeInterval(1)
                while child.isRunning && Date() < killDeadline {
                    usleep(50_000)
                }
            }
            if child.isRunning {
                log.write("xray (pid \(child.processIdentifier)) is still present after SIGKILL")
            } else {
                child.waitUntilExit()
            }
        }
        process = nil
        startedAt = nil
    }

    // MARK: - Config validation

    private func validateWithXray(_ data: Data) throws {
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            throw XraySupervisorError.binaryMissing(binaryPath)
        }

        let temporaryPath = try store.writeTemporaryConfig(data)
        defer { store.removeTemporaryFile(path: temporaryPath) }

        let validator = Process()
        validator.executableURL = URL(fileURLWithPath: binaryPath)
        validator.arguments = ["run", "-test", "-c", temporaryPath]
        validator.currentDirectoryURL = URL(fileURLWithPath: "/")
        validator.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        validator.standardOutput = pipe
        validator.standardError = pipe
        validator.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": "/var/root",
        ]

        do {
            try validator.run()
        } catch {
            throw XraySupervisorError.validationFailed(
                "Could not run xray config test: \(error.localizedDescription)"
            )
        }
        try? pipe.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(validationTimeout)
        while validator.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if validator.isRunning {
            validator.terminate()
            let termDeadline = Date().addingTimeInterval(1)
            while validator.isRunning && Date() < termDeadline {
                usleep(50_000)
            }
            if validator.isRunning {
                kill(validator.processIdentifier, SIGKILL)
            }
            _ = pipe.fileHandleForReading.readDataToEndOfFile()
            throw XraySupervisorError.validationFailed(
                "Xray config test timed out after \(Int(validationTimeout))s"
            )
        }
        validator.waitUntilExit()

        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: outputData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard validator.terminationStatus == 0 else {
            let detail = output.isEmpty ? "exit status \(validator.terminationStatus)" : truncate(output, limit: 1000)
            throw XraySupervisorError.validationFailed("Xray rejected the config: \(detail)")
        }
    }

    private func isValidConfigID(_ value: String) -> Bool {
        guard value.count <= XrayHelperConstants.maxConfigIDLength else { return false }
        return value.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    private func truncate(_ value: String, limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(limit)) + "…"
    }
}
