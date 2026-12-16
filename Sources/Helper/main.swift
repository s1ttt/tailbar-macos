import Darwin
import Foundation

// TailbarHelper is the single root LaunchDaemon embedded in Tailbar.app.
// It supervises the two tested shell workers as child processes:
//   Contents/Resources/Helper/tailscaled-wrapper.sh  -> /var/log/tailbar-tailscaled.log
//   Contents/Resources/Helper/tailscale-watchdog.sh  -> /var/log/tailbar-route-watchdog.log
// Keeping the launchd item count at one is what makes macOS show a single
// Tailbar background item instead of two shell-script document icons. The shell
// scripts keep managing tailscaled, proxy detection, routes and DNS exactly as
// before, and all of their stdout/stderr is appended to the existing log paths.

private let tailscaledLogPath = "/var/log/tailbar-tailscaled.log"
private let watchdogLogPath = "/var/log/tailbar-route-watchdog.log"

private func timestamp() -> String {
    var now = timeval()
    gettimeofday(&now, nil)
    var seconds = time_t(now.tv_sec)
    var parts = tm()
    localtime_r(&seconds, &parts)
    var buffer = [CChar](repeating: 0, count: 32)
    strftime(&buffer, buffer.count, "%Y-%m-%d %H:%M:%S", &parts)
    return String(cString: buffer)
}

final class AppendLog {
    let path: String
    private let handle: FileHandle?
    private let lock = NSLock()

    init?(path: String) {
        self.path = path
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return nil }
        self.handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func write(_ message: String) {
        let line = "\(timestamp()) [tailbar-helper] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        try? handle?.write(contentsOf: data)
    }

    var childHandle: FileHandle? { handle }
}

private final class ManagedChild {
    let name: String
    let scriptURL: URL
    let log: AppendLog
    var process: Process?
    var startedAt: Date?
    var nextAttempt = Date.distantPast
    var restartDelay: TimeInterval = 1

    init(name: String, scriptURL: URL, log: AppendLog) {
        self.name = name
        self.scriptURL = scriptURL
        self.log = log
    }

    var isRunning: Bool {
        process?.isRunning ?? false
    }

    func launch() {
        guard FileManager.default.isReadableFile(atPath: scriptURL.path) else {
            log.write("cannot start \(name): missing script \(scriptURL.path)")
            restartDelay = min(restartDelay * 2, 10)
            nextAttempt = Date().addingTimeInterval(restartDelay)
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log.childHandle
        process.standardError = log.childHandle

        var environment = ProcessInfo.processInfo.environment
        if environment["TAILBAR_FOLLOW_APP"] == nil {
            environment["TAILBAR_FOLLOW_APP"] = "1"
        }
        process.environment = environment

        do {
            try process.run()
        } catch {
            log.write("failed to launch \(name): \(error.localizedDescription)")
            restartDelay = min(restartDelay * 2, 10)
            nextAttempt = Date().addingTimeInterval(restartDelay)
            return
        }

        self.process = process
        startedAt = Date()
        restartDelay = 1
        log.write("started \(name) (pid \(process.processIdentifier)): \(scriptURL.path)")
    }

    func markExitedIfNeeded() {
        guard let process = process, !process.isRunning else { return }
        let ran = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        log.write("\(name) exited (status \(process.terminationStatus), reason \(process.terminationReason.rawValue)); will restart")
        self.process = nil
        startedAt = nil
        if ran >= 30 { restartDelay = 1 }
        nextAttempt = Date().addingTimeInterval(restartDelay)
        restartDelay = min(restartDelay * 2, 10)
    }

    func terminate() {
        guard let process = process, process.isRunning else { return }
        log.write("stopping \(name) (pid \(process.processIdentifier)) with SIGTERM")
        process.terminate()
    }

    func forceKill() {
        guard let process = process, process.isRunning else { return }
        log.write("\(name) (pid \(process.processIdentifier)) did not exit after SIGTERM; sending SIGKILL")
        kill(process.processIdentifier, SIGKILL)
    }
}

private final class HelperController {
    let children: [ManagedChild]
    let logs: [AppendLog]
    var stopping = false
    var reloadPlistOnStop = false
    var xraySupervisor: XraySupervisor?
    var socketServer: HelperSocketServer?

    init(children: [ManagedChild], logs: [AppendLog]) {
        self.children = children
        self.logs = logs
    }

    func logEverything(_ message: String) {
        for log in logs { log.write(message) }
        if logs.isEmpty {
            FileHandle.standardError.write(Data("\(timestamp()) [tailbar-helper] \(message)\n".utf8))
        }
    }

    func tick() {
        guard !stopping else { return }
        let now = Date()
        for child in children {
            child.markExitedIfNeeded()
            if child.process == nil, now >= child.nextAttempt {
                child.launch()
            }
        }
        xraySupervisor?.tick()
    }

    func requestShutdown(signalNumber: Int32) {
        shutdown(reason: "received signal \(signalNumber); stopping supervised helpers")
    }

    func requestRestartForUpdate(reloadPlist: Bool) {
        reloadPlistOnStop = reloadPlist
        shutdown(reason: reloadPlist
            ? "update installed; restarting helper and reloading LaunchDaemon plist"
            : "update installed; restarting helper")
    }

    private func shutdown(reason: String) {
        guard !stopping else { return }
        stopping = true
        logEverything(reason)

        socketServer?.stop()

        // Stop the bash workers first so the watchdog's TERM trap removes
        // routes/marker/scoped defaults while fail-closed is still active;
        // xraySupervisor.shutdown() then stops Xray and releases the pf anchor.
        for child in children { child.terminate() }
        xraySupervisor?.shutdown()

        // Give both bash workers time to run their TERM traps: the wrapper
        // disconnects/stops tailscaled cleanly and the watchdog removes its
        // routes, scoped default and exit-node DNS override.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline && children.contains(where: { $0.isRunning }) {
            usleep(100_000)
        }
        for child in children where child.isRunning {
            child.forceKill()
        }
        usleep(200_000)
        for child in children where child.isRunning {
            child.log.write("\(child.name) is still present after SIGKILL")
        }
        logEverything("stopped")
        if reloadPlistOnStop {
            HelperLaunchdPlistReload.schedule(plistPath: TailbarUpdateConstants.helperPlistPath,
                                              waitForCurrentProcessExit: true)
        }
        exit(0)
    }
}

private func resourceDirectory() -> URL? {
    let environment = ProcessInfo.processInfo.environment
    if let override = environment["TAILBAR_HELPER_RESOURCES"], !override.isEmpty {
        let url = URL(fileURLWithPath: override)
        if FileManager.default.fileExists(atPath: url.path) { return url }
    }

    let executable = (Bundle.main.executableURL
        ?? URL(fileURLWithPath: CommandLine.arguments[0])).standardizedFileURL
    var cursor = executable.deletingLastPathComponent()
    for _ in 0..<8 {
        if cursor.lastPathComponent == "Contents" {
            let candidate = cursor.appendingPathComponent("Resources/Helper")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        let contained = cursor.appendingPathComponent("Contents/Resources/Helper")
        if FileManager.default.fileExists(atPath: contained.path) { return contained }
        let parent = cursor.deletingLastPathComponent()
        if parent.path == cursor.path { break }
        cursor = parent
    }
    return nil
}

private func installSignalHandlers(_ controller: HelperController) -> [DispatchSourceSignal] {
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGTERM, SIGINT, SIGHUP] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            controller.requestShutdown(signalNumber: sig)
        }
        source.resume()
        sources.append(source)
    }
    return sources
}

private let wrapperLog: AppendLog = {
    guard let log = AppendLog(path: tailscaledLogPath) else {
        FileHandle.standardError.write(Data("\(timestamp()) [tailbar-helper] failed to open /var/log/tailbar-tailscaled.log\n".utf8))
        exit(1)
    }
    return log
}()

private let watchdogLog: AppendLog = {
    guard let log = AppendLog(path: watchdogLogPath) else {
        wrapperLog.write("failed to open /var/log/tailbar-route-watchdog.log")
        FileHandle.standardError.write(Data("\(timestamp()) [tailbar-helper] failed to open /var/log/tailbar-route-watchdog.log\n".utf8))
        exit(1)
    }
    return log
}()

private let xrayLogPath: String = {
    if let override = ProcessInfo.processInfo.environment["TAILBAR_XRAY_LOG"], !override.isEmpty {
        return override
    }
    return XrayHelperConstants.logPath
}()

private let xrayLog: AppendLog = {
    guard let log = AppendLog(path: xrayLogPath) else {
        wrapperLog.write("failed to open \(xrayLogPath)")
        FileHandle.standardError.write(Data("\(timestamp()) [tailbar-helper] failed to open \(xrayLogPath)\n".utf8))
        exit(1)
    }
    return log
}()

private func xrayBinaryPath() -> String {
    if let override = ProcessInfo.processInfo.environment["TAILBAR_XRAY_BIN"], !override.isEmpty {
        return override
    }
    let executable = (Bundle.main.executableURL
        ?? URL(fileURLWithPath: CommandLine.arguments[0])).standardizedFileURL
    return executable.deletingLastPathComponent().appendingPathComponent("xray").path
}

private func xrayConfigDirectoryPath() -> String {
    if let override = ProcessInfo.processInfo.environment["TAILBAR_XRAY_CONFIG_DIR"], !override.isEmpty {
        return override
    }
    return XrayHelperConstants.configDirectoryPath
}

private func helperSocketPath() -> String {
    if let override = ProcessInfo.processInfo.environment["TAILBAR_HELPER_SOCKET"], !override.isEmpty {
        return override
    }
    return XrayHelperConstants.socketPath
}

private let helperResources: URL = {
    guard let resources = resourceDirectory() else {
        let message = "cannot locate embedded helper scripts (Contents/Resources/Helper)"
        wrapperLog.write(message)
        watchdogLog.write(message)
        exit(1)
    }
    return resources
}()

private let wrapperURL = helperResources.appendingPathComponent("tailscaled-wrapper.sh")
private let watchdogURL = helperResources.appendingPathComponent("tailscale-watchdog.sh")

private let children: [ManagedChild] = {
    if ProcessInfo.processInfo.environment["TAILBAR_HELPER_SKIP_WORKERS"] == "1" {
        return []
    }
    return [
        ManagedChild(name: "tailscaled-wrapper", scriptURL: wrapperURL, log: wrapperLog),
        ManagedChild(name: "route-watchdog", scriptURL: watchdogURL, log: watchdogLog),
    ]
}()
private let controller = HelperController(children: children, logs: [wrapperLog, watchdogLog, xrayLog])
private let xraySupervisor = XraySupervisor(
    binaryPath: xrayBinaryPath(),
    configDirectoryPath: xrayConfigDirectoryPath(),
    log: xrayLog
)
private let updater = HelperUpdater(
    log: { message in xrayLog.write(message) },
    onRestartRequested: { reloadPlist in controller.requestRestartForUpdate(reloadPlist: reloadPlist) }
)
private let ipcServer = HelperSocketServer(
    socketPath: helperSocketPath(),
    log: { message in xrayLog.write("[ipc] \(message)") },
    handler: { request in
        if let updateResponse = updater.handleRequest(request) { return updateResponse }
        return xraySupervisor.handleRequest(request)
    }
)
controller.xraySupervisor = xraySupervisor
controller.socketServer = ipcServer
private let signalSources = installSignalHandlers(controller)
wrapperLog.write("starting Tailbar single helper; resources=\(helperResources.path)")
do {
    try ipcServer.start()
} catch {
    xrayLog.write("failed to start helper IPC server: \(error.localizedDescription)")
    wrapperLog.write("failed to start helper IPC server: \(error.localizedDescription)")
}

controller.tick()
let timer = Timer(timeInterval: 0.5, repeats: true) { _ in controller.tick() }
RunLoop.main.add(timer, forMode: .common)
withExtendedLifetime(signalSources) {
    RunLoop.main.run()
}
